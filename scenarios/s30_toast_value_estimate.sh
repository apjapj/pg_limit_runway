#!/usr/bin/env bash
# s30 (0.10.0): TOAST value IDs. A TOAST table holds at most about 4 billion out-of-line values, and the
# count cannot be read without reading the whole TOAST table. This builds one small enough to count:
#   lr_scen.docs: 3000 values of 6400 bytes (four chunks each) and 3000 of 2400 bytes (two chunks), stored
#                 EXTERNAL so none is compressed: 18000 chunks, 6000 values.
# After VACUUM, reltuples is the chunk count; a sample of about 100 blocks gives the share of chunks that
# start a value. The check is that the estimate lands within 15% of the true count. The findings list a
# TOAST table only from 1% of the IDs, so this small one is read through the helper they call;
# test/13 covers the finding itself, with reltuples set by hand.
. "$(dirname "$0")/lib.sh"
setup_schema
use_extension || skip "pg_limit_runway is not installed on this server"
psql_q -c "CREATE TABLE $SCHEMA.docs (id int, body text)" \
       -c "ALTER TABLE $SCHEMA.docs ALTER COLUMN body SET STORAGE EXTERNAL" \
       -c "INSERT INTO $SCHEMA.docs SELECT g, repeat(md5(g::text), 200) FROM generate_series(1, 3000) g" \
       -c "INSERT INTO $SCHEMA.docs SELECT g, repeat(md5(g::text), 75) FROM generate_series(1, 3000) g" \
       -c "VACUUM $SCHEMA.docs" >/dev/null
T=$(val "SELECT reltoastrelid::regclass FROM pg_class WHERE oid = '$SCHEMA.docs'::regclass")
say "the evidence, counted the expensive way (reads the whole TOAST table)"
note "chunks: $(val "SELECT count(*) FROM $T"), values: $(val "SELECT count(DISTINCT chunk_id) FROM $T"), reltuples: $(val "SELECT reltuples::bigint FROM pg_class WHERE oid = '$T'::regclass")"
say "what pg_limit_runway estimates (limit_runway_toast_values(), what the findings read)"
note "$(val "SELECT 'about ' || est_values || ' values from ' || chunks || ' chunks: ' || how FROM limit_runway_toast_values('$SCHEMA.docs')")"

say "checks"
assert_true "the chunk count is reltuples after VACUUM" "$(val "SELECT chunks = 18000 FROM limit_runway_toast_values('$SCHEMA.docs')")"
assert_true "the estimate is within 15% of the 6000 values" "$(val "SELECT abs(est_values - 6000) <= 900 FROM limit_runway_toast_values('$SCHEMA.docs')")"
assert_true "how says the values were estimated from a sample" "$(val "SELECT how LIKE 'chunks from reltuples; values estimated from a sample of %' FROM limit_runway_toast_values('$SCHEMA.docs')")"
assert_true "without a sample the values are the chunk count, the most there can be" "$(val "SELECT est_values = 18000 AND how LIKE '%the most there can be' FROM limit_runway_toast_values('$SCHEMA.docs', false)")"
assert_true "at the default min_used it is no row" "$(val "SELECT count(*) = 0 FROM limit_runway_findings() WHERE kind = 'toast values'")"
say "expected finding"
note "no toast values row for a table this small; the estimate it would carry is within 15% of 6000."
