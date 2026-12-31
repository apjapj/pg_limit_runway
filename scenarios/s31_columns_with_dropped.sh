#!/usr/bin/env bash
# s31 (0.10.0): the 1600-column limit, reached by a table that never had more than 151 columns at once.
#   lr_scen.churn:  ten rounds of 150 columns added and dropped, then 99 more added: 1600 numbers used,
#                   100 live columns. The next ADD COLUMN fails.
#   lr_scen.half:   850 added, 800 dropped: 851 of 1600 used, 51 live.
# VACUUM FULL is run on churn to show it gives no number back.
. "$(dirname "$0")/lib.sh"
setup_schema
use_extension || skip "pg_limit_runway is not installed on this server"
psql_q -c "CREATE TABLE $SCHEMA.churn (id int)" -c "CREATE TABLE $SCHEMA.half (id int)" >/dev/null
psql_q -c "DO \$\$BEGIN FOR i IN 1..10 LOOP
             FOR j IN 1..150 LOOP EXECUTE format('ALTER TABLE $SCHEMA.churn ADD COLUMN c%s_%s int', i, j); END LOOP;
             FOR j IN 1..150 LOOP EXECUTE format('ALTER TABLE $SCHEMA.churn DROP COLUMN c%s_%s', i, j); END LOOP;
           END LOOP;
           FOR j IN 1..99 LOOP EXECUTE format('ALTER TABLE $SCHEMA.churn ADD COLUMN d%s int', j); END LOOP;
           FOR j IN 1..850 LOOP EXECUTE format('ALTER TABLE $SCHEMA.half ADD COLUMN c%s int', j); END LOOP;
           FOR j IN 1..800 LOOP EXECUTE format('ALTER TABLE $SCHEMA.half DROP COLUMN c%s', j); END LOOP; END\$\$" >/dev/null
psql_q -c "VACUUM FULL $SCHEMA.churn" >/dev/null
say "what the usual check shows: the live columns"
note "churn: $(val "SELECT count(*) FROM information_schema.columns WHERE table_schema = '$SCHEMA' AND table_name = 'churn'") columns in information_schema"
say "what actually happens"
note "ALTER TABLE ... ADD COLUMN: $(try_sql "ALTER TABLE $SCHEMA.churn ADD COLUMN one_more int")"
say "the evidence"
note "pg_class.relnatts after VACUUM FULL: $(val "SELECT relnatts FROM pg_class WHERE oid = '$SCHEMA.churn'::regclass"), dropped: $(val "SELECT count(*) FROM pg_attribute WHERE attrelid = '$SCHEMA.churn'::regclass AND attnum > 0 AND attisdropped")"
finding "$SCHEMA.%"

say "checks"
assert_finding "$SCHEMA.churn" "full" "%VACUUM FULL and CLUSTER keep%" "" "%has 1600 columns, 1500 of them dropped: ADD COLUMN fails" 1
assert_finding "$SCHEMA.half" "in use" "" "" "%has used 851 of 1600 column numbers, 800 of them by dropped columns" 4
assert_true "no command for a full table: no one statement takes the numbers back" "$(val "SELECT count(*) = 0 FROM limit_runway_command() WHERE kind = 'columns'")"
say "expected finding"
note "columns / $SCHEMA.churn: 1600 of 1600, full, class 1; $SCHEMA.half: 851 of 1600, in use, class 4."
