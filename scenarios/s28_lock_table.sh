#!/usr/bin/env bash
# s28 (0.10.0): the shared lock table. Its size is max_locks_per_transaction x (MaxBackends +
# max_prepared_transactions) locked objects; 14 to 18 let it grow into spare shared memory, 19 does not.
#   lr_scen_s28_hold: a session holding advisory locks for 60% of that size (advisory locks are never
#                     fast-path, so each is an entry), sampled by the minute sampler: a 'peak' row.
#   lr_scen_s28_fill: a second session taking advisory locks until the server refuses one. While it
#                     holds them, a new connection is tried, and refused too.
# The failure point varies with what else uses spare shared memory, so it goes to the raw log only.
. "$(dirname "$0")/lib.sh"
setup_schema
use_extension || skip "pg_limit_runway is not installed on this server"
cap=$(val "SELECT capacity FROM limit_runway_lock_table()")
n=$(( cap * 6 / 10 ))
note "lock table size: $cap entries (max_locks_per_transaction $(val "SHOW max_locks_per_transaction"))"
start_session s28_hold "SELECT count(pg_advisory_lock(g)) FROM generate_series(1, $n) g;"
wait_for "(SELECT count(*) FROM pg_locks l JOIN pg_stat_activity a ON a.pid = l.pid WHERE a.application_name = 'lr_scen_s28_hold' AND l.locktype = 'advisory') = $n" 60 "the holder's $n advisory locks"
val "SELECT count(*) FROM limit_runway_sample_connections()" >/dev/null
say "what pg_limit_runway says, with 60% held"
note "$(val "SELECT kind || ' ' || object || ': ' || state || ', ' || round(100 * used_fraction) || '% or more of ' || limit_value FROM limit_runway_findings() WHERE kind = 'lock table'" | sed -E 's/: peak, [0-9]+%/: peak, 60%/')"

say "checks"
assert_true "one 'lock table' row for the server, a sampled peak of at least 60% of the size, class 4" "$(val "SELECT count(*) = 1 AND min(state) = 'peak' AND min(used_fraction) >= 0.6 AND min(limit_value) = $cap AND min(rank_class) = 4 FROM limit_runway_findings() WHERE kind = 'lock table' AND object = 'server'")"
assert_true "the then names the holding session" "$(val "SELECT array_to_string(\"then\", ' ') LIKE '%holds % of the % entries now (postgres, ''lr_scen_s28_hold'', idle)%' FROM limit_runway_findings() WHERE kind = 'lock table'")"
assert_true "the command doubles max_locks_per_transaction, and needs a restart" "$(val "SELECT command = format('ALTER SYSTEM SET max_locks_per_transaction = %s;', current_setting('max_locks_per_transaction')::int * 2) AND note LIKE 'takes effect only after a restart%' FROM limit_runway_command() WHERE kind = 'lock table'")"

say "what actually happens when it fills"
start_session s28_fill "DO \$\$DECLARE i int := 0; BEGIN LOOP i := i + 1; BEGIN PERFORM pg_advisory_lock(1000000 + i); EXCEPTION WHEN out_of_memory THEN RAISE NOTICE 'lr_s28_full after %', i - 1; EXIT; END; END LOOP; END\$\$;"
for i in $(seq 1 120); do
    e=$(try_sql "SELECT 1")
    [ -n "$e" ] && break
    sleep 0.5
done
note "a new connection while it is full: $( [[ "$e" == *"out of shared memory"* ]] && echo "refused: out of shared memory" || echo "${e:-not refused}")"
pkill -P "$(cat "$RUNDIR/session_s28_fill.pid")" 2>/dev/null; kill "$(cat "$RUNDIR/session_s28_fill.pid")" 2>/dev/null
wait_for "(SELECT count(*) FROM pg_stat_activity WHERE application_name = 'lr_scen_s28_fill') = 0" 60 "the filler to go"
assert_true "a new connection was refused with out of shared memory while the table was full" "$( [[ "$e" == *"out of shared memory"* ]] && echo t || echo f)"
assert_true "afterwards the peak row is still there, and the server answers" "$(val "SELECT count(*) = 1 FROM limit_runway_findings() WHERE kind = 'lock table' AND state = 'peak'")"
say "expected finding"
note "lock table / server: a peak of 60% or more, class 4; when it fills, new connections fail with out of shared memory."
