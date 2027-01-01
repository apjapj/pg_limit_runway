#!/usr/bin/env bash
# s24 (0.9.0): integer keys the application numbers, with no sequence to sample.
#   s24_orders.id:   int4 primary key, highest value 2000000000, filled by the application. Read through the
#                    end of its primary-key index: 147483647 of 2147483647 values left.
#   s24_lines.id:    the second column of a composite primary key (order_id, id). 0.9.0 gave it a
#                    not-checked row; 0.9.1 reads no later column of a composite key as a counter,
#                    and limit_runway_unwatched() says so. order_id, the leading column, is read.
#   s24_events.id:   int8 primary key, far from its limit: read, and no row.
. "$(dirname "$0")/lib.sh"
setup_schema
use_extension || skip "pg_limit_runway is not installed on this server"
psql_q -c "CREATE TABLE $SCHEMA.s24_orders (id int4 PRIMARY KEY, v text)" \
       -c "INSERT INTO $SCHEMA.s24_orders SELECT 2000000000 - g, 'x' FROM generate_series(0, 999) g" \
       -c "CREATE TABLE $SCHEMA.s24_lines (order_id int4, id int4, PRIMARY KEY (order_id, id))" \
       -c "INSERT INTO $SCHEMA.s24_lines SELECT 1, g FROM generate_series(1, 100) g" \
       -c "CREATE TABLE $SCHEMA.s24_events (id int8 PRIMARY KEY)" \
       -c "INSERT INTO $SCHEMA.s24_events SELECT g FROM generate_series(1, 100) g" \
       -c "ANALYZE $SCHEMA.s24_orders, $SCHEMA.s24_lines, $SCHEMA.s24_events" >/dev/null

say "what limit_runway_keys() reads"
psql -X -P pager=off -c "
SELECT object, key_kind, coltype, index_name, max_value, read_at IS NOT NULL AS read, reason
  FROM limit_runway_keys() WHERE tbl_schema = '$SCHEMA' ORDER BY object"
finding "$SCHEMA.s24_%"

say "checks"
assert_finding $SCHEMA.s24_orders.id 'no rate yet' '%the application numbers this key%' '' '147483647 of 2147483647 values left above the highest key, 2000000000 (integer primary key, numbered by the application)' 3
assert_true "read through the primary-key index, and says so" "$(val "SELECT read_via = 'index $SCHEMA.s24_orders_pkey' FROM limit_runway_findings() WHERE object = '$SCHEMA.s24_orders.id'")"
assert_finding $SCHEMA.s24_lines.id none
assert_true "0.9.1: the composite key's column is named as no counter" "$(val "SELECT reason = 'no sequence, and not a counter: a later column of the composite primary key (order_id, id), so its values need not rise; an id numbered this way is not watched' FROM limit_runway_unwatched() WHERE object = '$SCHEMA.s24_lines.id'")"
assert_finding $SCHEMA.s24_events.id none
assert_true "limit_runway_unwatched() lists only the composite key's later column" "$(val "SELECT array_agg(object ORDER BY object) = ARRAY['$SCHEMA.s24_lines.id'] FROM limit_runway_unwatched() WHERE object LIKE '$SCHEMA.%'")"
assert_true "the command widens the int4 key" "$(val "SELECT command = 'ALTER TABLE $SCHEMA.s24_orders ALTER COLUMN id TYPE bigint;' FROM limit_runway_command() WHERE object = '$SCHEMA.s24_orders.id'")"
say "expected finding"
note "s24_orders.id: 93% used, no rate yet, read through its index. s24_lines.id: no finding, and listed as no counter."
