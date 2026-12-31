-- test/15_time_budget.sql (0.10.0): limit_runway.time_budget, and a stable order.
-- On a busy server with 20,000 tables, slow disks made a call outrun a 30 s statement_timeout and lose
-- every kind. Past limit_runway_time_budget() the optional per-relation reads (file sizes,
-- behind-the-data reads, key reads, TOAST samples) are left for a later call, one not-established row
-- per kind, and every other kind is still reported. Wall time is no test on a shared runner, so the
-- budget is set to 0 here: every optional read is past it from the start.
-- Also the order: the view and limit_runway_text() break the last ties by kind and detail, so the same
-- findings always come in the same order (0.9.x gave two rows with the same object, such as a
-- database's XID and MultiXact ages, in plan order, which changed after a major upgrade).
\set ON_ERROR_STOP 1
\set QUIET 1
\o /dev/null
SET client_min_messages = warning;
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap;
CREATE EXTENSION IF NOT EXISTS pg_limit_runway;
TRUNCATE limit_runway_history;
CREATE SCHEMA lr_tb;
-- A key the application numbers, near its limit; a serial table with rows; both never analyzed.
CREATE TABLE lr_tb.k (id int4 PRIMARY KEY);
INSERT INTO lr_tb.k SELECT 2147000000 + g FROM generate_series(1, 100) g;
CREATE TABLE lr_tb.s (id serial PRIMARY KEY, body text);
INSERT INTO lr_tb.s (body) SELECT 'x' FROM generate_series(1, 10);
CREATE TEMP TABLE full_run AS SELECT kind, object, state, detail FROM limit_runway_findings(0);
\o
SELECT plan(14);

SELECT is((SELECT budget::text || '|' || coalesce(bad_value, '-') FROM limit_runway_time_budget()), '00:00:20|-',
          'the default budget is 20 s');
SET LOCAL limit_runway.time_budget = 'soon';
SELECT is((SELECT budget::text || '|' || coalesce(bad_value, '-') FROM limit_runway_time_budget()), '00:00:20|soon',
          'a value that is no interval falls back to 20 s and is named, rather than failing the call');
SET LOCAL limit_runway.time_budget = '-5 s';
SELECT is((SELECT budget::text || '|' || coalesce(bad_value, '-') FROM limit_runway_time_budget()), '00:00:20|-5 s',
          'a negative interval falls back to 20 s too');
SET LOCAL limit_runway.time_budget = '8s';
SELECT is((SELECT budget::text FROM limit_runway_time_budget()), '00:00:08', 'an interval is taken as it is');
SET LOCAL statement_timeout = '3s';
SELECT is((SELECT budget::text FROM limit_runway_time_budget()), '00:00:02',
          'two thirds of statement_timeout, where that is less, so the answer comes before the timeout');
SET LOCAL statement_timeout = 0;
SELECT ok((SELECT deadline = statement_timestamp() + budget FROM limit_runway_time_budget()),
          'the deadline counts from the start of the statement');

SET LOCAL limit_runway.time_budget = '0';
CREATE TEMP TABLE no_time AS SELECT kind, object, state, detail FROM limit_runway_findings(0);
SELECT is((SELECT count(*)::int FROM full_run
            WHERE object IN ('relations not sized', 'sequences not read against their data', 'keys not read', 'TOAST tables not sampled')),
          0, 'with the default budget nothing is left unread here');
SELECT ok(EXISTS (SELECT 1 FROM no_time WHERE kind = 'relation size' AND object = 'relations not sized'
                     AND state = 'not established'
                     AND detail ~ '^not checked: the file sizes of [0-9]+ relation\(s\) were not read in this call, as limit_runway.time_budget \(00:00:00\) was reached'),
          'past the budget the file sizes are one not-established row');
SELECT ok(EXISTS (SELECT 1 FROM no_time WHERE kind = 'sequence' AND object = 'sequences not read against their data'
                     AND detail LIKE '%limit_runway.time_budget (00:00:00) was reached%lr_tb.s.id%'),
          'the behind-the-data reads are one row, naming the budget and the sequence');
SELECT ok(EXISTS (SELECT 1 FROM no_time WHERE kind = 'key' AND object = 'keys not read'
                     AND detail LIKE '%limit_runway.time_budget (00:00:00) was reached%lr_tb.k.id%'),
          'the key reads are one row, naming the budget and the key');
SELECT is((SELECT count(*)::int FROM full_run f
            WHERE f.kind IN ('sequence', 'xid', 'multixact', 'connections', 'replication slots', 'wal senders',
                             'prepared transactions', 'lock table', 'notify queue', 'columns')
              AND f.object NOT IN ('sequences not read against their data')
              AND NOT EXISTS (SELECT 1 FROM no_time n WHERE n.kind = f.kind AND n.object = f.object)),
          0, 'every sequence, wraparound, connection and server-wide row is still there');
SELECT ok(EXISTS (SELECT 1 FROM no_time WHERE kind = 'sequence' AND object = 'lr_tb.s.id'),
          'the sequence''s own limit is reported without its data read');
RESET limit_runway.time_budget;

-- The order: the view is findings in the full order, and the text function says it uses the same.
SELECT is((SELECT array_agg(kind || '|' || object || '|' || detail) FROM limit_runway),
          (SELECT array_agg(kind || '|' || object || '|' || detail
                            ORDER BY rank_class, until_date NULLS LAST, used_fraction DESC NULLS LAST, object, kind, detail)
             FROM limit_runway_findings()),
          'the view orders by kind and detail after the object, so ties always come out the same way');
SELECT ok(pg_get_functiondef('limit_runway_text(numeric, interval)'::regprocedure)
            LIKE '%ORDER BY f.rank_class, f.until_date NULLS LAST, f.used_fraction DESC NULLS LAST, f.object, f.kind, f.detail%',
          'limit_runway_text() breaks the ties the same way');
SELECT * FROM finish();
ROLLBACK;
