#!/usr/bin/env bash
# s25 (0.9.0): server-wide replication slots against max_replication_slots. Six of the default ten slots are
# taken: 60% used, a row with kind 'replication slots' and object 'server', separate from the per-slot
# 'replication slot' rows, which are about each slot's WAL.
. "$(dirname "$0")/lib.sh"
setup_schema
use_extension || skip "pg_limit_runway is not installed on this server"
max=$(val "SHOW max_replication_slots")
[ "$max" = 10 ] || skip "max_replication_slots is $max, not the default 10 this scenario counts against"
for i in 1 2 3 4 5 6; do psql_q -c "SELECT pg_create_physical_replication_slot('lr_scen_s25_$i')" >/dev/null; done
note "slots now: $(val "SELECT count(*) FROM pg_replication_slots")"
say "what pg_limit_runway says"
while IFS= read -r line; do note "$line"; done < <(val "SELECT t FROM limit_runway_text() t WHERE t LIKE '% replication slots server: %'")

say "checks"
assert_true "one 'replication slots' row for the server: 6 of 10, 60% used, in use (class 4)" "$(val "SELECT count(*) = 1 AND min(current_value) = 6 AND min(limit_value) = 10 AND min(used_fraction) = 0.6 AND min(state) = 'in use' AND min(rank_class) = 4 FROM limit_runway_findings() WHERE kind = 'replication slots' AND object = 'server'")"
assert_true "slots that reserve no WAL have no per-slot rows, so the count is the only row about them" "$(val "SELECT count(*) = 0 FROM limit_runway_findings() WHERE kind = 'replication slot' AND object LIKE 'lr_scen_s25_%'")"
assert_true "the command doubles the setting, and says it needs a restart" "$(val "SELECT command = 'ALTER SYSTEM SET max_replication_slots = 20;' AND note LIKE 'takes effect only after a restart%' FROM limit_runway_command() WHERE kind = 'replication slots'")"
say "expected finding"
note "replication slots / server: 6 of 10 in use, class 4, after anything with a date."
