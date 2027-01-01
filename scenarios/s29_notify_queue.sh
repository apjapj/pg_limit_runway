#!/usr/bin/env bash
# s29 (0.10.0): the NOTIFY queue. One queue for the server; a listener that does not read holds every
# message after its position, and once the queue is full every transaction that sent a NOTIFY fails at
# COMMIT. The queue is 8 GB at the default settings, so this fills a measured share of it, not all:
#   lr_scen_s29_idle:   LISTENs, then sits idle in an open transaction: a candidate holder.
#   2000 notifications of about 8 kB: about 0.2% of the 1048576-page queue.
# min_used is set low enough for that share to be a row. The full queue and its COMMIT error are
# measured with max_notify_queue_pages = 64 in the lab (docs/rate.md), which this server cannot change
# without a restart.
. "$(dirname "$0")/lib.sh"
setup_schema
use_extension || skip "pg_limit_runway is not installed on this server"
start_session s29_idle "LISTEN lr_scen_s29; BEGIN; SELECT 1;"
wait_for "(SELECT count(*) FROM pg_stat_activity WHERE application_name = 'lr_scen_s29_idle' AND state = 'idle in transaction') = 1" 30 "the listener idle in a transaction"
for b in 1 2 3 4; do
    psql_q -c "DO \$\$BEGIN FOR i IN 1..500 LOOP PERFORM pg_notify('lr_scen_s29', i::text || repeat('x', 7900)); END LOOP; END\$\$" >/dev/null
done
say "the evidence"
note "pg_notification_queue_usage() > 0.001: $(val "SELECT pg_notification_queue_usage() > 0.001")"
say "what pg_limit_runway says, at min_used 0.001"
note "$(val "SELECT kind || ' ' || object || ': ' || state || ', ' || limit_value || ' pages' FROM limit_runway_findings(0.001) WHERE kind = 'notify queue'")"

say "checks"
assert_true "one 'notify queue' row for the server, the share now, class 4" "$(val "SELECT count(*) = 1 AND min(state) = 'current, not a peak' AND min(current_value) > 1000 AND min(rank_class) = 4 FROM limit_runway_findings(0.001) WHERE kind = 'notify queue' AND object = 'server'")"
assert_true "the then names the session idle in a transaction as a candidate holder" "$(val "SELECT array_to_string(\"then\", ' ') LIKE '%(postgres, ''lr_scen_s29_idle'') has been idle in transaction since % if it listens, the queue cannot be emptied until that transaction ends%' FROM limit_runway_findings(0.001) WHERE kind = 'notify queue'")"
assert_true "and points at the server log's WARNING for the exact process" "$(val "SELECT array_to_string(\"then\", ' ') LIKE '%the server log''s WARNING \"NOTIFY queue is ...% full\" names the process furthest behind%' FROM limit_runway_findings(0.001) WHERE kind = 'notify queue'")"
assert_true "no command: no one statement empties the queue" "$(val "SELECT count(*) = 0 FROM limit_runway_command() WHERE kind = 'notify queue'")"
psql_q -c "SELECT pg_terminate_backend(pid) FROM pg_stat_activity WHERE application_name = 'lr_scen_s29_idle'" >/dev/null
psql_q -c "NOTIFY lr_scen_s29_other" >/dev/null
wait_for "pg_notification_queue_usage() = 0" 30 "the queue to empty once the listener is gone"
assert_true "once the listener is gone the queue empties, and the row goes at the default min_used" "$(val "SELECT count(*) = 0 FROM limit_runway_findings() WHERE kind = 'notify queue'")"
say "expected finding"
note "notify queue / server: the share now, class 4, naming lr_scen_s29_idle as the candidate that holds it."
