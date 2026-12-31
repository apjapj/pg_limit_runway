-- test/10_min_span_and_new_kinds.sql (0.9.0): the minimum sampling span, the three appended columns, and
-- the new kinds' commands. Every sample is laid down relative to now(), which is one instant in this
-- transaction, so each span is exact.
\set ON_ERROR_STOP 1
\set QUIET 1
\o /dev/null
SET client_min_messages = warning;
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap;
CREATE EXTENSION IF NOT EXISTS pg_limit_runway;
TRUNCATE limit_runway_history;
CREATE SCHEMA lr_m;
CREATE SEQUENCE lr_m.s AS int MAXVALUE 1000;
SELECT setval('lr_m.s', 800);
-- 790 then 800, ten seconds apart: 86400 a day so far.
INSERT INTO limit_runway_history (sampled_at, kind, object, position, limit_value, epoch) VALUES
  (now() - interval '10 seconds', 'sequence', 'lr_m.s', 790, 1000, 0),
  (now(),                         'sequence', 'lr_m.s', 800, 1000, 0);
CREATE TABLE lr_m.fresh (id int8 PRIMARY KEY);
\o
SELECT plan(20);

-- ---------------------------------------------------------------- the minimum span
SELECT is((SELECT min_span FROM limit_runway_min_span()), interval '1 day', 'the default minimum span is 1 day');
SELECT is((SELECT state || '|' || (until_date IS NULL) FROM limit_runway_findings() WHERE object = 'lr_m.s'), 'no rate yet|true',
          'two samples ten seconds apart give no date');
SELECT ok((SELECT detail FROM limit_runway_findings() WHERE object = 'lr_m.s')
          LIKE '%2 samples over 00:00:10 so far, and a date needs samples over at least 1 day (limit_runway.min_span): the first date from about %',
          'and the detail says why, and when the first date can come');
SELECT is((SELECT first_date_at FROM limit_runway_projection('sequence', 'lr_m.s')), now() - interval '10 seconds' + interval '1 day',
          'first_date_at is the oldest sample of the epoch plus the minimum');
SELECT is((SELECT rate_source || '|' || (until_date IS NULL) FROM limit_runway_rate('sequence', 'lr_m.s')), 'too short|true',
          'limit_runway_rate() says too short, with no date');
SELECT is((SELECT limit_runway_urgency(rank_class, until_date, used_fraction, '30 days') FROM limit_runway_findings() WHERE object = 'lr_m.s'), 5,
          'the urgency goes by the share used (80%: 5), not by a date under a day (6)');
SET LOCAL limit_runway.min_span = '5 seconds';
SELECT is((SELECT state || '|' || rate_span FROM limit_runway_findings() WHERE object = 'lr_m.s'), 'projected|00:00:10',
          'a shorter minimum gives the date, and rate_span is the ten seconds behind it');
SET LOCAL limit_runway.min_span = '0';
SELECT is((SELECT state FROM limit_runway_findings() WHERE object = 'lr_m.s'), 'projected', 'a minimum of 0 is the 0.8.0 behaviour');
SET LOCAL limit_runway.min_span = 'soon';
SELECT is((SELECT min_span || '|' || bad_value FROM limit_runway_min_span()), '1 day|soon', 'a value that is not an interval falls back to 1 day');
SELECT ok((SELECT detail FROM limit_runway_findings() WHERE object = 'lr_m.s') LIKE '%limit_runway.min_span is ''soon'', not an interval of zero or more: the default, 1 day, is used%',
          'and the finding says so rather than failing');
SET LOCAL limit_runway.min_span = '-1 day';
SELECT is((SELECT min_span FROM limit_runway_min_span()), interval '1 day', 'a negative value falls back to 1 day too');
RESET limit_runway.min_span;

-- ---------------------------------------------------------------- the appended columns
SELECT is((SELECT count(*)::int FROM limit_runway_findings(0) WHERE observed_at IS NULL), 0, 'every row says when its value was read');
SELECT is((SELECT read_via || '|' || current_value FROM limit_runway_findings(0) WHERE kind = 'relation size' AND object = 'lr_m.fresh'),
          'file size|0', 'a never-analyzed table has a relation size row at min_used 0, read from its file size');
SELECT is((SELECT limit_value FROM limit_runway_findings(0) WHERE kind = 'relation size' AND object = 'lr_m.fresh'),
          4294967295::numeric * current_setting('block_size')::numeric, 'against 2^32 - 1 blocks of block_size');
SELECT is((SELECT count(*)::int FROM limit_runway_findings(0) WHERE kind = 'prepared transactions'),
          CASE WHEN current_setting('max_prepared_transactions')::int > 0 THEN 1 ELSE 0 END,
          'prepared transactions get a row only where max_prepared_transactions turns them on');

-- ---------------------------------------------------------------- commands for the new kinds
SELECT is((SELECT command FROM limit_runway_command_row(4, 'wal senders', 'server', NULL, NULL, 0.9, 10)),
          'ALTER SYSTEM SET max_wal_senders = 20;', 'wal senders: double the setting');
SELECT is((SELECT command FROM limit_runway_command_row(1, 'prepared transactions', 'server', NULL, NULL, NULL, 4)),
          'ALTER SYSTEM SET max_prepared_transactions = 8;', 'prepared transactions: double the setting');
SELECT is((SELECT count(*)::int FROM limit_runway_command_row(3, 'key', 'lr_m.fresh.id', NULL, NULL, 0.9, 9223372036854775807)), 0,
          'a bigint key has no wider type, so no command');
SELECT is((SELECT count(*)::int FROM limit_runway_command_row(3, 'relation size', 'lr_m.fresh', NULL, NULL, 0.9, 1)), 0,
          'no one statement shrinks a relation, so no command');
SELECT is((SELECT command FROM limit_runway_command_row(3, 'key', 'lr_m.fresh.id', NULL, NULL, 0.9, 2147483647)),
          'ALTER TABLE lr_m.fresh ALTER COLUMN id TYPE bigint;', 'an int4 key widens to bigint');

SELECT * FROM finish();
ROLLBACK;
