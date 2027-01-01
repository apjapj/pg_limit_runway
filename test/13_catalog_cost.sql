-- test/13_catalog_cost.sql (0.9.1): the readers' cost must not grow with the square of the catalog.
-- 0.9.1's first build looked up the owner of every never-analyzed TOAST table with a query that reads
-- all of pg_class, once per candidate: on 20,000 tables with a text column each, findings took minutes
-- and the daily check's 30 s statement_timeout cancelled it. Wall time is no test on a shared runner,
-- so this counts the pg_class rows each call reads by sequential scan (pg_stat_xact_sys_tables) and
-- requires fewer than 60 full passes over pg_class, however many tables there are. Also the cap on
-- behind-the-data reads, limit_runway.data_reads, and that an empty table needs no read.
\set ON_ERROR_STOP 1
\set QUIET 1
\o /dev/null
SET client_min_messages = warning;
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap;
CREATE EXTENSION IF NOT EXISTS pg_limit_runway;
TRUNCATE limit_runway_history;
CREATE SCHEMA lr_c;
-- 600 never-analyzed tables with a TOAST table and two indexes each: 1,200 relations with reltuples -1.
SELECT format('CREATE TABLE lr_c.t%s (id int PRIMARY KEY, body text, v int); CREATE INDEX ON lr_c.t%s (v);', g, g)
  FROM generate_series(1, 600) g \gexec
-- Three serial tables behind their data, for the limit_runway.data_reads cap; one empty serial table.
CREATE SCHEMA lr_d;
CREATE TABLE lr_d.s1 (id serial PRIMARY KEY); INSERT INTO lr_d.s1 VALUES (1), (2), (3);
CREATE TABLE lr_d.s2 (id serial PRIMARY KEY); INSERT INTO lr_d.s2 VALUES (1), (2), (3);
CREATE TABLE lr_d.s3 (id serial PRIMARY KEY); INSERT INTO lr_d.s3 VALUES (1), (2), (3);
CREATE TABLE lr_d.s4 (id serial PRIMARY KEY);
CREATE FUNCTION pg_temp.passes(q text) RETURNS numeric LANGUAGE plpgsql AS $$
DECLARE before bigint; after bigint; n numeric;
BEGIN
  SELECT seq_tup_read INTO before FROM pg_stat_xact_sys_tables WHERE relid = 'pg_catalog.pg_class'::regclass;
  EXECUTE q;
  SELECT seq_tup_read INTO after FROM pg_stat_xact_sys_tables WHERE relid = 'pg_catalog.pg_class'::regclass;
  SELECT count(*) INTO n FROM pg_class;
  RETURN round((after - before) / n, 1);
END $$;
\o
SELECT plan(8);
SELECT cmp_ok(pg_temp.passes('SELECT count(*) FROM limit_runway_findings()'), '<', 60::numeric,
              'limit_runway_findings() reads pg_class fewer than 60 times over, with 1,200 never-analyzed relations');
SELECT cmp_ok(pg_temp.passes('SELECT count(*) FROM limit_runway_sample()'), '<', 60::numeric,
              'limit_runway_sample() reads pg_class fewer than 60 times over');
SELECT cmp_ok(pg_temp.passes('SELECT count(*) FROM limit_runway_unwatched()'), '<', 60::numeric,
              'limit_runway_unwatched() reads pg_class fewer than 60 times over');
SELECT cmp_ok(pg_temp.passes('SELECT count(*) FROM limit_runway_keys(true)'), '<', 60::numeric,
              'limit_runway_keys(true) reads pg_class fewer than 60 times over');
SELECT cmp_ok(pg_temp.passes('SELECT count(*) FROM limit_runway_text()'), '<', 60::numeric,
              'limit_runway_text() reads pg_class fewer than 60 times over');
SELECT is((SELECT count(*)::int FROM limit_runway_findings() WHERE object LIKE 'lr\_d.%' AND state = 'behind the data'), 3,
          'all three sequences behind their data are found, and the empty table is not');
SET LOCAL limit_runway.data_reads = 1;
SELECT is((SELECT count(*)::int FROM limit_runway_findings() WHERE object LIKE 'lr\_d.%' AND state = 'behind the data'), 1,
          'with limit_runway.data_reads 1, one behind-the-data read is made');
SELECT ok(EXISTS (SELECT 1 FROM limit_runway_findings()
                   WHERE object = 'sequences not read against their data' AND state = 'not established'
                     AND detail ~ 'whether [0-9]+ sequence\(s\) are behind their data was not read in this call \(limit_runway.data_reads is 1'),
          'the sequences past limit_runway.data_reads are one not-established row');
RESET limit_runway.data_reads;
SELECT * FROM finish();
ROLLBACK;
