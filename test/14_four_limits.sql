-- test/14_four_limits.sql (0.10.0): the shared lock table, the NOTIFY queue, TOAST value IDs and the
-- 1600-column limit. Each is built small inside this transaction: advisory locks for the lock table,
-- a peak laid down in the history for the queue, a TOAST table whose reltuples is set by hand for the
-- estimate, and a table with dropped columns for the column count.
\set ON_ERROR_STOP 1
\set QUIET 1
\o /dev/null
SET client_min_messages = warning;
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap;
CREATE EXTENSION IF NOT EXISTS pg_limit_runway;
TRUNCATE limit_runway_history;
CREATE SCHEMA lr_f;
-- 300 advisory locks in this transaction: each one is a locked object in the shared table, never fast-path.
SELECT pg_advisory_xact_lock(g) FROM generate_series(1, 300) g;
-- The column count: 900 added, 850 of them dropped, so 901 numbers used and 51 columns left.
CREATE TABLE lr_f.wide (id int);
DO $$BEGIN FOR i IN 1..900 LOOP EXECUTE format('ALTER TABLE lr_f.wide ADD COLUMN c%s int', i); END LOOP;
             FOR i IN 1..850 LOOP EXECUTE format('ALTER TABLE lr_f.wide DROP COLUMN c%s', i); END LOOP; END$$;
-- The TOAST estimate: 400 values stored out of line in four chunks each, 200 in two chunks each.
CREATE TABLE lr_f.docs (id int, body text);
ALTER TABLE lr_f.docs ALTER COLUMN body SET STORAGE EXTERNAL;
INSERT INTO lr_f.docs SELECT g, repeat(md5(g::text), 200) FROM generate_series(1, 400) g;
INSERT INTO lr_f.docs SELECT g, repeat(md5(g::text), 75) FROM generate_series(1, 200) g;
\o
SELECT plan(26);

-- ---------------------------------------------------------------- the lock table
SELECT is((SELECT capacity FROM limit_runway_lock_table()),
          current_setting('max_locks_per_transaction')::numeric
          * (current_setting('max_connections')::numeric
             + CASE WHEN current_setting('server_version_num')::int >= 180000
                    THEN current_setting('autovacuum_worker_slots', true)::numeric
                    ELSE current_setting('autovacuum_max_workers')::numeric END
             + current_setting('max_worker_processes')::numeric + current_setting('max_wal_senders')::numeric
             + CASE WHEN current_setting('server_version_num')::int >= 170000 THEN 2 ELSE 1 END
             + current_setting('max_prepared_transactions')::numeric),
          'the size is max_locks_per_transaction x (MaxBackends + max_prepared_transactions), MaxBackends by this major''s formula');
SELECT ok((SELECT objects >= 300 AND entries >= objects AND top_pid = pg_backend_pid() AND top_locks >= 300
             FROM limit_runway_lock_table()),
          'the 300 advisory locks are locked objects, and this session holds the most');
SELECT is((SELECT state || '|' || rank_class FROM limit_runway_findings(0) WHERE kind = 'lock table'), 'current, not a peak|4',
          'without samples the lock table row is the count now');
SELECT ok((SELECT "then" FROM limit_runway_findings(0) WHERE kind = 'lock table')::text LIKE format('%%process %s holds %%', pg_backend_pid()),
          'and it names the process holding the most entries');
SELECT ok((SELECT "then" FROM limit_runway_findings(0) WHERE kind = 'lock table')::text
          ~ format('the size is max_locks_per_transaction \(%s\) x the [0-9]+ server processes .* entries now \([^,]+, (''[^'']*''|no application_name), ',
                   current_setting('max_locks_per_transaction')),
          'the process count is a whole number, and the application_name is quoted');
SELECT is((SELECT count(*)::int FROM limit_runway_findings() WHERE kind = 'lock table'), 0,
          'at the default min_used a lightly used lock table gives no row');
INSERT INTO limit_runway_history (sampled_at, kind, object, position, limit_value, epoch)
SELECT now() - interval '2 hours', 'lock table', 'server', capacity * 0.8, capacity, 0 FROM limit_runway_lock_table();
SELECT is((SELECT state || '|' || used_fraction || '|' || (observed_at = now() - interval '2 hours') FROM limit_runway_findings() WHERE kind = 'lock table'),
          'peak|0.8000|true', 'a sampled peak of 80% is the row, observed when it was sampled');
INSERT INTO limit_runway_history (sampled_at, kind, object, position, limit_value, epoch)
SELECT now() - interval '1 hour', 'lock table', 'server', capacity * 1.3, capacity, 0 FROM limit_runway_lock_table();
SELECT ok((SELECT used_fraction = 1
                  AND detail LIKE CASE WHEN current_setting('server_version_num')::int >= 190000
                                       THEN '%: full at the peak, when new locks and new connections failed'
                                       ELSE '%: past the size reserved at start at the peak' END
             FROM limit_runway_findings() WHERE kind = 'lock table'),
          'a peak past the reserved size is 100%, never more: full on 19, past its size (in spare shared memory) before');
SELECT is((SELECT command FROM limit_runway_command_row(4, 'lock table', 'server', NULL, NULL, 0.9, 1000)),
          format('ALTER SYSTEM SET max_locks_per_transaction = %s;', current_setting('max_locks_per_transaction')::int * 2),
          'the command doubles max_locks_per_transaction');
SELECT ok((SELECT note FROM limit_runway_command_row(4, 'lock table', 'server', NULL, NULL, 0.9, 1000)) LIKE 'takes effect only after a restart, and every standby%',
          'and says it needs a restart and the standbys');

-- ---------------------------------------------------------------- the NOTIFY queue
SELECT ok((SELECT used >= 0 AND max_pages = CASE WHEN current_setting('server_version_num')::int >= 170000
                                              THEN current_setting('max_notify_queue_pages', true)::numeric ELSE 1048576 END
             FROM limit_runway_notify_queue()),
          'the queue''s size is max_notify_queue_pages on 17 and later, 1048576 pages before');
SELECT is((SELECT state FROM limit_runway_findings(0) WHERE kind = 'notify queue'), 'current, not a peak',
          'without samples the queue row is the share now');
INSERT INTO limit_runway_history (sampled_at, kind, object, position, limit_value, epoch)
SELECT now() - interval '30 minutes', 'notify queue', 'server', max_pages * 0.6, max_pages, 0 FROM limit_runway_notify_queue();
SELECT is((SELECT state || '|' || used_fraction FROM limit_runway_findings() WHERE kind = 'notify queue'), 'peak|0.6000',
          'a sampled peak of 60% is the row at the default min_used');
SELECT is((SELECT count(*)::int FROM limit_runway_command_row(4, 'notify queue', 'server', NULL, NULL, 0.9, 100)), 0,
          'no one statement empties the queue, so there is no command');

-- ---------------------------------------------------------------- the minute sampler
\o /dev/null
DELETE FROM limit_runway_history WHERE kind IN ('lock table', 'notify queue');
CREATE TEMP TABLE m1 AS SELECT * FROM limit_runway_sample_connections(date_trunc('hour', now()) + interval '1 minute');
CREATE TEMP TABLE m2 AS SELECT * FROM limit_runway_sample_connections(date_trunc('hour', now()) + interval '2 minutes');
\o
SELECT is((SELECT string_agg(kind || ':' || sampled, ',' ORDER BY kind) FROM m1 WHERE kind <> 'connections'), 'lock table:1,notify queue:1',
          'the minute sampler records the lock table and the queue, once at the first sample of the hour');
SELECT is((SELECT sampled::int FROM m2 WHERE kind = 'notify queue'), 0,
          'and not again in the hour while nothing is higher (the lock table here can rise: each temp table adds a lock)');

-- ---------------------------------------------------------------- TOAST value IDs
SELECT ok((SELECT how LIKE 'chunks from the file size%' AND chunks > 0 FROM limit_runway_toast_values('lr_f.docs', false)),
          'a TOAST table never vacuumed is counted from its file size');
SELECT ok((SELECT est_values = chunks AND how LIKE '%values counted as one a chunk, the most there can be' FROM limit_runway_toast_values('lr_f.docs', false)),
          'without a sample, the values are the chunk count, the most there can be');
-- 2000 chunks for 600 values, as VACUUM would record. The sample reads ten runs of ten blocks.
UPDATE pg_class SET reltuples = 2000 WHERE oid = (SELECT reltoastrelid FROM pg_class WHERE oid = 'lr_f.docs'::regclass);
SELECT ok((SELECT est_values BETWEEN 500 AND 700 FROM limit_runway_toast_values('lr_f.docs', true)),
          'the sampled share of chunks that start a value estimates the 600 values from 2000 chunks, within about 15%');
SELECT is((SELECT count(*)::int FROM limit_runway_toast_values('lr_f.wide')), 1,
          'a table with no TOAST storage in use still answers');
-- Three billion chunks, as a large TOAST table would record: about 900 million values (the sample sees
-- somewhat fewer, since most of its blocks hold the four-chunk values), around 20% of the IDs.
UPDATE pg_class SET reltuples = 3000000000 WHERE oid = (SELECT reltoastrelid FROM pg_class WHERE oid = 'lr_f.docs'::regclass);
SELECT ok((SELECT current_value BETWEEN 600000000 AND 1100000000 AND state = 'no rate yet' AND limit_value = 4294950912
             FROM limit_runway_findings(0.15) WHERE kind = 'toast values' AND object = 'lr_f.docs'),
          'the estimate is a finding from min_used, against about 4 billion IDs');
SELECT ok((SELECT read_via LIKE 'estimate: chunks from reltuples; values estimated from a sample of %' FROM limit_runway_findings(0.15) WHERE kind = 'toast values' AND object = 'lr_f.docs'),
          'and read_via says it is an estimate, and how it was made');
SELECT is((SELECT count(*)::int FROM limit_runway_findings() WHERE kind = 'toast values' AND object = 'lr_f.docs'), 0,
          'below the default min_used it is no row');

-- ---------------------------------------------------------------- columns
SELECT is((SELECT current_value || '|' || state || '|' || rank_class FROM limit_runway_findings() WHERE kind = 'columns' AND object = 'lr_f.wide'),
          '901|in use|4', 'dropped columns count: 51 columns, 901 of 1600 numbers used');
SELECT ok((SELECT detail LIKE '%850 of them by dropped columns' FROM limit_runway_findings() WHERE kind = 'columns' AND object = 'lr_f.wide'),
          'and the detail says how many are dropped');
\o /dev/null
DO $$BEGIN FOR i IN 1..699 LOOP EXECUTE format('ALTER TABLE lr_f.wide ADD COLUMN d%s int', i); END LOOP; END$$;
\o
SELECT is((SELECT current_value || '|' || state || '|' || rank_class FROM limit_runway_findings() WHERE kind = 'columns' AND object = 'lr_f.wide'),
          '1600|full|1', 'at 1600 the table is full: ADD COLUMN fails');

SELECT * FROM finish();
ROLLBACK;
