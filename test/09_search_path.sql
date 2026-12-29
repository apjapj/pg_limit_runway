-- test/09_search_path.sql (0.8.0): every function runs with a pinned search_path.
--
-- A caller, or a sibling extension calling in, can put a writable schema ahead of pg_catalog. With
-- the caller's search_path, a function there named like one the bodies call (now(), say) would run
-- in place of the real one. Every function in the extension now sets search_path = pg_catalog,
-- pg_temp. This checks the setting on each function, then calls the readers and the samplers with
-- a schema ahead of pg_catalog that shadows now() and statement_timestamp() with functions that
-- raise. All of it rolls back.
\set ON_ERROR_STOP 1
\set QUIET 1
\o /dev/null
SET client_min_messages = warning;
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap;
CREATE EXTENSION IF NOT EXISTS pg_limit_runway;
\o
SELECT plan(9);

SELECT is((SELECT count(*)::int FROM pg_proc p JOIN pg_depend d ON d.objid = p.oid AND d.classid = 'pg_proc'::regclass
            JOIN pg_extension e ON e.oid = d.refobjid AND e.extname = 'pg_limit_runway'
           WHERE NOT coalesce('search_path=pg_catalog, pg_temp' = ANY (p.proconfig), false)),
          0, 'every function of the extension sets search_path = pg_catalog, pg_temp');
SELECT cmp_ok((SELECT count(*)::int FROM pg_proc p JOIN pg_depend d ON d.objid = p.oid AND d.classid = 'pg_proc'::regclass
                JOIN pg_extension e ON e.oid = d.refobjid AND e.extname = 'pg_limit_runway'), '>=', 15,
              'and the check above saw the functions (15 or more)');

\o /dev/null
CREATE SCHEMA lr_shadow;
CREATE FUNCTION lr_shadow.now() RETURNS timestamptz LANGUAGE plpgsql AS
  $$BEGIN RAISE EXCEPTION 'shadowed now() was called'; END$$;
CREATE FUNCTION lr_shadow.statement_timestamp() RETURNS timestamptz LANGUAGE plpgsql AS
  $$BEGIN RAISE EXCEPTION 'shadowed statement_timestamp() was called'; END$$;
CREATE TEMP TABLE lr_sp_ext AS
  SELECT n.nspname AS s FROM pg_extension e JOIN pg_namespace n ON n.oid = e.extnamespace WHERE e.extname = 'pg_limit_runway';
\o
SELECT set_config('search_path', format('lr_shadow, pg_catalog, %I', (SELECT s FROM lr_sp_ext)), true) IS NOT NULL AS set;

SELECT throws_ok('SELECT now()', 'P0001', 'shadowed now() was called',
                 'the fixture works: with lr_shadow ahead of pg_catalog, a plain now() is the shadow');
SELECT lives_ok('SELECT count(*) FROM limit_runway_findings(0)', 'limit_runway_findings() does not call the shadow');
SELECT lives_ok('SELECT count(*) FROM limit_runway_text(0)', 'limit_runway_text() does not call the shadow');
SELECT lives_ok('SELECT count(*) FROM limit_runway_command(0)', 'limit_runway_command() does not call the shadow');
SELECT lives_ok('SELECT count(*) FROM limit_runway', 'the view does not call the shadow');
SELECT lives_ok('SELECT count(*) FROM limit_runway_sample()', 'limit_runway_sample() does not call the shadow');
SELECT lives_ok('SELECT count(*) FROM limit_runway_sample_connections()', 'limit_runway_sample_connections() does not call the shadow');

SELECT * FROM finish();
ROLLBACK;
