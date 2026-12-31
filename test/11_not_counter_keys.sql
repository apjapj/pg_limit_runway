-- test/11_not_counter_keys.sql (0.9.1): keys that are no counter. 0.9.0 read every integer key column
-- with no sequence as a counter, so a hash (a pg_stat_statements queryid) or a column that is only part
-- of a composite key was reported "near its limit" from its first rows. Every value here is derived
-- from the row number by a fixed hash, so the run is the same each time.
\set ON_ERROR_STOP 1
\set QUIET 1
\o /dev/null
SET client_min_messages = warning;
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap;
CREATE EXTENSION IF NOT EXISTS pg_limit_runway;
TRUNCATE limit_runway_history;
CREATE SCHEMA lr_k;
-- The family's own case: a hash in a composite unique index, with another index leading with it.
CREATE TABLE lr_k.stmt_history (sampled_at timestamptz, dbid oid, queryid bigint, toplevel boolean);
CREATE UNIQUE INDEX ON lr_k.stmt_history (sampled_at, dbid, queryid, toplevel);
CREATE INDEX ON lr_k.stmt_history (queryid);
INSERT INTO lr_k.stmt_history SELECT now(), 1, 9000000000000000000 + g, true FROM generate_series(1, 50) g;
-- pg_query_regress's other key: the hash leads a composite key (queryid, toplevel), each value twice.
CREATE TABLE lr_k.stmt_alert (queryid bigint, toplevel boolean, PRIMARY KEY (queryid, toplevel));
INSERT INTO lr_k.stmt_alert SELECT hashtextextended(g::text, 3), t FROM generate_series(1, 300) g, (VALUES (true), (false)) v(t);
-- A partitioned table's application-numbered id, which must lead a key that includes the partition key.
CREATE TABLE lr_k.events (id int4, created_at date, PRIMARY KEY (id, created_at)) PARTITION BY RANGE (created_at);
CREATE TABLE lr_k.events_2026 PARTITION OF lr_k.events FOR VALUES FROM ('2026-01-01') TO ('2027-01-01');
CREATE TABLE lr_k.events_2027 PARTITION OF lr_k.events FOR VALUES FROM ('2027-01-01') TO ('2028-01-01');
INSERT INTO lr_k.events SELECT 2050000000 + g, DATE '2026-12-30' + (g % 3) FROM generate_series(1, 3000) g;
-- A single-column bigint key holding hashes, over the whole signed range; analyzed.
CREATE TABLE lr_k.hashed (id bigint PRIMARY KEY);
INSERT INTO lr_k.hashed SELECT DISTINCT hashtextextended(g::text, 0) FROM generate_series(1, 500) g;
-- The same, never analyzed (reltuples -1): the gaps decide alone.
CREATE TABLE lr_k.hashed_new (id bigint PRIMARY KEY);
INSERT INTO lr_k.hashed_new SELECT DISTINCT hashtextextended(g::text, 7) FROM generate_series(1, 500) g;
-- An int4 key holding non-negative pseudo-random numbers.
CREATE TABLE lr_k.random4 (id int4 PRIMARY KEY);
INSERT INTO lr_k.random4 SELECT DISTINCT hashtext(g::text) & 2147483647 FROM generate_series(1, 2000) g;
-- Real counters, which must still be reported: dense near the int4 maximum; counting by 16; one
-- imported row far above 1000 counted ones; dense but never analyzed.
CREATE TABLE lr_k.counter (id int4 PRIMARY KEY);
INSERT INTO lr_k.counter SELECT 2100000000 + g FROM generate_series(1, 3000) g;
CREATE TABLE lr_k.stepped (id bigint PRIMARY KEY);
INSERT INTO lr_k.stepped SELECT 6000000000000000000 + g * 16 FROM generate_series(1, 3000) g;
CREATE TABLE lr_k.jumped (id int4 PRIMARY KEY);
INSERT INTO lr_k.jumped SELECT g FROM generate_series(1, 1000) g;
INSERT INTO lr_k.jumped VALUES (2141000000);
CREATE TABLE lr_k.counter_new (id int4 PRIMARY KEY);
INSERT INTO lr_k.counter_new SELECT 2000000000 + g FROM generate_series(1, 500) g;
ANALYZE lr_k.stmt_history, lr_k.stmt_alert, lr_k.events_2026, lr_k.events_2027, lr_k.hashed, lr_k.random4, lr_k.counter, lr_k.stepped, lr_k.jumped;
CREATE TEMP TABLE kf AS SELECT * FROM limit_runway_findings() WHERE object LIKE 'lr_k.%';
CREATE TEMP TABLE ku AS SELECT * FROM limit_runway_unwatched() WHERE object LIKE 'lr_k.%';
\o
SELECT plan(16);

-- ---------------------------------------------------------------- not counters: no finding, and said so
SELECT is((SELECT count(*)::int FROM kf WHERE object = 'lr_k.stmt_history.queryid'), 0,
          'a hash in a later column of a composite key is not a finding, though its highest value is near the bigint maximum');
SELECT is((SELECT reason FROM ku WHERE object = 'lr_k.stmt_history.queryid'),
          'no sequence, and not a counter: a later column of the composite unique index (sampled_at, dbid, queryid, toplevel), so its values need not rise; an id numbered this way is not watched',
          'and limit_runway_unwatched() names the composite key');
SELECT is((SELECT count(*)::int FROM kf WHERE object = 'lr_k.stmt_alert.queryid'), 0,
          'a hash leading a composite key, each value repeated, is not a finding');
SELECT ok((SELECT reason FROM ku WHERE object = 'lr_k.stmt_alert.queryid') LIKE '%spread like a hash%',
          'the leading column is read, and the spread rule over its distinct values says why');
SELECT is((SELECT array_agg(object ORDER BY object) FROM kf WHERE object IN ('lr_k.hashed.id', 'lr_k.hashed_new.id', 'lr_k.random4.id')), NULL,
          'single-column keys holding hashes or random numbers, bigint or int4, analyzed or not, are not findings');
SELECT ok((SELECT reason FROM ku WHERE object = 'lr_k.hashed.id')
          LIKE 'no sequence, and not a counter: its values are spread like a hash, random or time-based number, not handed out one by one: the four highest are % apart, and about % rows span -% to %',
          'and the reason gives the gaps, the row count and the range');
SELECT ok((SELECT reason FROM ku WHERE object = 'lr_k.hashed_new.id') LIKE '%an uncounted number of rows span%',
          'a table never analyzed says its rows are not counted');
SELECT ok((SELECT reason FROM ku WHERE object = 'lr_k.random4.id') LIKE '%spread like a hash%',
          'the int4 random key is listed the same way');
SELECT is((SELECT not_counter IS NULL AND max_value IS NOT NULL FROM limit_runway_keys(false) WHERE object = 'lr_k.hashed.id'), false,
          'with p_read false nothing is read, so the spread rule cannot apply and no value is given');

-- ---------------------------------------------------------------- counters: still reported
SELECT is((SELECT state || ' ' || current_value FROM kf WHERE object = 'lr_k.counter.id'), 'no rate yet 2100003000',
          'a dense counter at 97.8% of int4 is still a finding');
SELECT is((SELECT state FROM kf WHERE object = 'lr_k.stepped.id'), 'no rate yet',
          'a counter that steps evenly by 16 is a counter: equal gaps');
SELECT is((SELECT state || ' ' || current_value FROM kf WHERE object = 'lr_k.jumped.id'), 'no rate yet 2141000000',
          'one row imported far above the rest is still read as a counter: the gaps below it are 1');
SELECT is((SELECT state FROM kf WHERE object = 'lr_k.counter_new.id'), 'no rate yet',
          'a dense counter never analyzed is still a finding: its gaps are 1');
SELECT is((SELECT state || ' ' || current_value || ' ' || read_via FROM kf WHERE object = 'lr_k.events.id'),
          'no rate yet 2050003000 index lr_k.events_pkey',
          'a partitioned table''s id leading (id, created_at) is still a finding, read through the partitioned index');

-- ---------------------------------------------------------------- the sampler agrees
\o /dev/null
SELECT * FROM limit_runway_sample();
\o
SELECT is((SELECT array_agg(object ORDER BY object) FROM limit_runway_history WHERE kind = 'key' AND object LIKE 'lr_k.%'),
          ARRAY['lr_k.counter.id', 'lr_k.counter_new.id', 'lr_k.events.id', 'lr_k.jumped.id', 'lr_k.stepped.id'],
          'limit_runway_sample() records the counters and none of the keys that are no counter');
SELECT is((SELECT count(*)::int FROM limit_runway_keys() WHERE object LIKE 'lr_k.%' AND not_counter IS NOT NULL), 5,
          'limit_runway_keys() marks the five that are no counter');

SELECT * FROM finish();
ROLLBACK;
