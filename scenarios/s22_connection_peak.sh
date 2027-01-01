#!/usr/bin/env bash
# s22 (0.8.0): a connection storm that is over before anyone looks. A role with a limit of 4 opens three
# sessions for a few seconds, then they go. Every check that counts pg_stat_activity, including
# pg_limit_runway through 0.7.3, sees 0 of 4 afterwards. limit_runway_sample_connections(), run every
# minute, recorded the three, and the finding reports the peak over the window instead.
. "$(dirname "$0")/lib.sh"
setup_schema
use_extension || skip "pg_limit_runway is not installed on this server"
psql_q -c "CREATE ROLE lr_scen_peak LOGIN PASSWORD 'test' CONNECTION LIMIT 4" >/dev/null
export PGPASSWORD=test

say "before the storm: the sampler records the quiet minute"
note "sampled: $(val "SELECT sampled FROM limit_runway_sample_connections() WHERE kind = 'connections'")"

say "the storm: three sessions for lr_scen_peak"
start_session p1 "SELECT 1;" "-U lr_scen_peak"
start_session p2 "SELECT 1;" "-U lr_scen_peak"
start_session p3 "SELECT 1;" "-U lr_scen_peak"
wait_for "(SELECT count(*) = 3 FROM pg_stat_activity WHERE usename = 'lr_scen_peak')" 20 "the three sessions"
note "the minute's sample: $(val "SELECT sampled > 0 FROM limit_runway_sample_connections() WHERE kind = 'connections'") (something written)"
before=$(val "SELECT count(*) FROM limit_runway_history WHERE kind = 'connections' AND object = 'role lr_scen_peak'")
val "SELECT sampled FROM limit_runway_sample_connections()" >/dev/null
note "the same hour again, nothing higher: $before row(s) for the role before, $(val "SELECT count(*) FROM limit_runway_history WHERE kind = 'connections' AND object = 'role lr_scen_peak'") after"

say "after the storm"
for f in "$RUNDIR"/session_p*.pid; do pid=$(cat "$f"); pkill -P "$pid" 2>/dev/null; kill "$pid" 2>/dev/null; rm -f "$f"; done
val "SELECT count(pg_terminate_backend(pid)) FROM pg_stat_activity WHERE usename = 'lr_scen_peak'" >/dev/null
wait_for "(SELECT count(*) = 0 FROM pg_stat_activity WHERE usename = 'lr_scen_peak')" 20 "the sessions to go"
psql -X -P pager=off -c "SELECT rolname, rolconnlimit, (SELECT count(*) FROM pg_stat_activity WHERE usename = rolname) AS in_use_now
                           FROM pg_roles WHERE rolname = 'lr_scen_peak'"
finding "role lr_scen_peak"

say "checks"
assert_true "a count now sees nothing: 0 of 4" "$(val "SELECT count(*) = 0 FROM pg_stat_activity WHERE usename = 'lr_scen_peak'")"
assert_true "the history holds the peak, 3" "$(val "SELECT max(position) = 3 FROM limit_runway_history WHERE kind = 'connections' AND object = 'role lr_scen_peak'")"
assert_true "a repeat sample in the same hour with nothing higher writes no row for the role" "$(val "SELECT count(*) = 2 FROM limit_runway_history WHERE kind = 'connections' AND object = 'role lr_scen_peak'")"
assert_finding 'role lr_scen_peak' peak '%superusers are exempt%' '' '3 of 4 connections at the peak over the last 7 days (%), 0 in use now' 4
psql_q -c "SET limit_runway.peak_window = '1 second'" -c "SELECT pg_sleep(1.2)" >/dev/null
assert_true "with a window shorter than the time since the peak, there is no row: 0 of 4 is below min_used" "$(val "SET limit_runway.peak_window = '1 second'; SELECT count(*) = 0 FROM limit_runway_findings() WHERE object = 'role lr_scen_peak'" | tail -1)"
say "expected finding"
note "lr_scen_peak: 3 of 4 at the peak, 0 now: class 4, ranked by the peak's share, not by the count now."
note "Without connection samples the row is the count now, 'current, not a peak', as before 0.8.0."
