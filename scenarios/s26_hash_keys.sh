#!/usr/bin/env bash
# s26 (0.9.1): keys that hold hashes are no counters. 0.9.0 reported both of these "near the bigint
# limit" from their first rows, and the alerts ranked them at level 4; a daily check found it on a
# server where pg_query_regress keeps pg_stat_statements queryids.
#   s26_stmt_history.queryid: a hash in a composite unique index (sampled_at, dbid, queryid), with an
#                             index of its own that leads with it, as pg_query_regress keeps it.
#   s26_tokens.id:            a single-column bigint key filled with hashes over the whole signed range.
#   s26_orders.id:            a real counter the application numbers, at 97.6% of int4: still reported.
. "$(dirname "$0")/lib.sh"
setup_schema
use_extension || skip "pg_limit_runway is not installed on this server"
psql_q -c "CREATE TABLE $SCHEMA.s26_stmt_history (sampled_at timestamptz, dbid oid, queryid bigint)" \
       -c "CREATE UNIQUE INDEX ON $SCHEMA.s26_stmt_history (sampled_at, dbid, queryid)" \
       -c "CREATE INDEX ON $SCHEMA.s26_stmt_history (queryid)" \
       -c "INSERT INTO $SCHEMA.s26_stmt_history SELECT '2026-12-31', 1, hashtextextended(g::text, 0) FROM generate_series(1, 400) g" \
       -c "CREATE TABLE $SCHEMA.s26_tokens (id bigint PRIMARY KEY)" \
       -c "INSERT INTO $SCHEMA.s26_tokens SELECT DISTINCT hashtextextended(g::text, 1) FROM generate_series(1, 400) g" \
       -c "CREATE TABLE $SCHEMA.s26_orders (id int4 PRIMARY KEY)" \
       -c "INSERT INTO $SCHEMA.s26_orders SELECT 2097000000 + g FROM generate_series(1, 1000) g" \
       -c "ANALYZE $SCHEMA.s26_stmt_history, $SCHEMA.s26_tokens, $SCHEMA.s26_orders" >/dev/null

say "the highest values limit_runway_keys() reads, and why a key is no counter"
psql -X -P pager=off -c "
SELECT object, key_kind, round(max_value / typmax, 4) AS share_of_max, not_counter IS NOT NULL AS not_counter
  FROM limit_runway_keys() WHERE tbl_schema = '$SCHEMA' ORDER BY object"
finding "$SCHEMA.s26_%"

say "checks"
assert_true "the hash keys' highest values are past half the bigint maximum, which 0.9.0 reported" "$(val "SELECT (SELECT max(queryid) FROM $SCHEMA.s26_stmt_history) > 4611686018427387904 AND (SELECT max(id) FROM $SCHEMA.s26_tokens) > 4611686018427387904")"
assert_finding $SCHEMA.s26_stmt_history.queryid none
assert_finding $SCHEMA.s26_tokens.id none
assert_true "limit_runway_unwatched() names the composite key" "$(val "SELECT reason = 'no sequence, and not a counter: a later column of the composite unique index (sampled_at, dbid, queryid), so its values need not rise; an id numbered this way is not watched' FROM limit_runway_unwatched() WHERE object = '$SCHEMA.s26_stmt_history.queryid'")"
assert_true "and says the single-column key's values are spread like a hash" "$(val "SELECT reason LIKE 'no sequence, and not a counter: its values are spread like a hash, random or time-based number%' FROM limit_runway_unwatched() WHERE object = '$SCHEMA.s26_tokens.id'")"
assert_finding $SCHEMA.s26_orders.id 'no rate yet' '%the application numbers this key%' '' '50482647 of 2147483647 values left above the highest key, 2097001000 (integer primary key, numbered by the application)' 3
say "expected finding"
note "s26_orders.id only: 97.6% used, no rate yet. The two hash keys are no finding, and"
note "limit_runway_unwatched() says why for each."
