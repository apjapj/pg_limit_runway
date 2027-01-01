-- test/05_upgrade.sql: the update paths, which nothing else runs.
--
-- Every other test installs the default version from scratch, so no gate ever executes a
-- pg_limit_runway--X--Y.sql: the riskiest SQL in a release, the DROP FUNCTION / CREATE pairs and the
-- grants they take with them, ships unexercised. This installs 0.3.0, updates through the chain, and
-- asserts what the changelog promises: the findings function and the two readers that depend on it
-- come back with the new column, the Act stage appears, PUBLIC still has nothing, and a monitor
-- role's grant is gone until it is re-issued. The whole file runs in one transaction and rolls back.
\set ON_ERROR_STOP 1
\set QUIET 1
\o /dev/null
SET client_min_messages = warning;
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap;
-- Create an old version rather than the released one, so this exercises the update path itself.
-- Drop first: a server may already carry the extension, and the CI scenario jobs install it before
-- pg_prove, so CREATE EXTENSION ... VERSION would otherwise refuse it as already existing. The drop
-- is inside the transaction and is rolled back with it, so a pre-installed 0.6.0 comes back.
DROP EXTENSION IF EXISTS pg_limit_runway;
CREATE EXTENSION pg_limit_runway VERSION '0.3.0';
\o
SELECT plan(34);

-- ---------------------------------------------------------------- before the update
SELECT hasnt_function('limit_runway_command', ARRAY['numeric'],
                      '0.3.0 has no limit_runway_command(), so the update has something to add');
SELECT hasnt_column('limit_runway', 'from_date',
                    '0.3.0 has no from_date, so the update is what adds the Act stage its bound');
\o /dev/null
CREATE ROLE lr_up;
GRANT SELECT ON limit_runway TO lr_up;
GRANT EXECUTE ON FUNCTION limit_runway_text(numeric, interval) TO lr_up;
\o

-- Stop at 0.5.2 so the additive 0.6.0 step is exercised on its own: a grant taken just before it
-- must still be there afterwards.
ALTER EXTENSION pg_limit_runway UPDATE TO '0.5.2';
\o /dev/null
GRANT EXECUTE ON FUNCTION limit_runway_findings(numeric, interval) TO lr_up;
\o
-- Stop at 0.8.0: the 0.6.0 to 0.8.0 steps are additive, and 0.9.0 drops findings() again.
ALTER EXTENSION pg_limit_runway UPDATE TO '0.8.0';

-- ---------------------------------------------------------------- after the update to 0.8.0
SELECT is((SELECT extversion FROM pg_extension WHERE extname = 'pg_limit_runway'), '0.8.0',
          'ALTER EXTENSION UPDATE TO 0.8.0 reaches 0.8.0');
SELECT has_function('limit_runway_sample_connections', ARRAY['timestamp with time zone'],
                    'the 0.7.3 -> 0.8.0 update adds the connection sampler');
SELECT ok(NOT has_function_privilege('public', 'limit_runway_sample_connections(timestamptz)', 'EXECUTE'),
          'the connection sampler is closed to PUBLIC, like limit_runway_sample()');
SELECT ok(has_function_privilege('lr_up', 'limit_runway_findings(numeric,interval)', 'EXECUTE'),
          'the 0.5.2 -> 0.6.0 additive update kept a grant taken before it');
SELECT has_function('limit_runway_unwatched', ARRAY[]::text[],
                    'the unwatched-key function exists after the update');
SELECT has_function('limit_runway_rate', ARRAY['text', 'text'],
                    'the rate reader exists after the update');
SELECT ok(NOT has_function_privilege('public', 'limit_runway_unwatched()', 'EXECUTE'),
          'and it is closed to PUBLIC like the other readers');
SELECT has_column('limit_runway', 'from_date',
                  'the recreated view carries the new from_date column the Act stage needs');
SELECT has_function('limit_runway_command', ARRAY['numeric'],
                    'the Act stage exists after the update');
SELECT ok(NOT has_function_privilege('public', 'limit_runway_command(numeric)', 'EXECUTE'),
          'the new function is closed to PUBLIC after the update, like the readers');
SELECT ok(NOT has_function_privilege('public', 'limit_runway_findings(numeric,interval)', 'EXECUTE'),
          'the recreated findings function is still closed to PUBLIC: the update restates the REVOKE');
SELECT ok(NOT has_function_privilege('public', 'limit_runway_text(numeric,interval)', 'EXECUTE'),
          'the recreated text function is still closed to PUBLIC');
SELECT ok(NOT has_table_privilege('lr_up', 'limit_runway', 'SELECT'),
          'the DROP of the view took a monitor role''s grant with it, which is the re-grant the changelog warns about');
\o /dev/null
GRANT SELECT ON limit_runway TO lr_up;
GRANT EXECUTE ON FUNCTION limit_runway_command(numeric) TO lr_up;
\o
SELECT ok(has_table_privilege('lr_up', 'limit_runway', 'SELECT')
          AND has_function_privilege('lr_up', 'limit_runway_command(numeric)', 'EXECUTE'),
          'the re-issued grants stick, so the documented remedy works');

SELECT ok(pg_get_functiondef('limit_runway_findings(numeric,interval)'::regprocedure)
           LIKE '%pg_stat_lock%',
          'the upgrade installs the PostgreSQL 19 lock-statistics branch in limit_runway_findings()');

-- ---------------------------------------------------------------- 0.8.0 -> 0.9.0
-- findings() gains three columns, so it, the view and the text function are dropped and recreated. A
-- grant on limit_runway_rate() must survive (pg_config_risk reads it), and one on findings() must not.
\o /dev/null
GRANT EXECUTE ON FUNCTION limit_runway_findings(numeric, interval) TO lr_up;
GRANT EXECUTE ON FUNCTION limit_runway_rate(text, text) TO lr_up;
\o
-- A view of the caller's own on limit_runway stops the update by name, before anything changes.
\o /dev/null
CREATE VIEW lr_mine AS SELECT kind, object FROM limit_runway;
\o
SELECT throws_like('ALTER EXTENSION pg_limit_runway UPDATE',
                   '%these depend on them: view lr_mine%',
                   'a dependent view stops the 0.9.0 update, named');
SELECT is((SELECT extversion FROM pg_extension WHERE extname = 'pg_limit_runway'), '0.8.0',
          'and nothing changed: still 0.8.0');
\o /dev/null
DROP VIEW lr_mine;
\o
ALTER EXTENSION pg_limit_runway UPDATE TO '0.9.0';
SELECT is((SELECT extversion FROM pg_extension WHERE extname = 'pg_limit_runway'), '0.9.0',
          'ALTER EXTENSION UPDATE TO ''0.9.0'' reaches 0.9.0');
SELECT has_column('limit_runway', 'rate_span', 'the recreated view carries rate_span');
SELECT has_column('limit_runway', 'read_via', 'and read_via');
SELECT has_column('limit_runway', 'observed_at', 'and observed_at');
SELECT ok(NOT has_function_privilege('lr_up', 'limit_runway_findings(numeric,interval)', 'EXECUTE'),
          'the DROP of findings() took the monitor role''s grant, as the update''s WARNING says');
SELECT ok(has_function_privilege('lr_up', 'limit_runway_rate(text,text)', 'EXECUTE'),
          'limit_runway_rate() keeps its row type, so its grant survives');
SELECT ok(NOT has_function_privilege('public', 'limit_runway_findings(numeric,interval)', 'EXECUTE')
          AND NOT has_function_privilege('public', 'limit_runway_text(numeric,interval)', 'EXECUTE'),
          'the recreated readers are closed to PUBLIC');
SELECT ok(NOT has_function_privilege('public',
            'limit_runway_command_row(integer,text,text,timestamptz,timestamptz,numeric,numeric)', 'EXECUTE'),
          'the recreated internal Act helper is closed to PUBLIC');
SELECT ok(pg_get_functiondef('limit_runway_projection(text,text)'::regprocedure) LIKE '%min_span%',
          'the update installs the minimum-span rule in the projection');

-- ---------------------------------------------------------------- 0.9.0 -> 0.9.1
-- keys() gains not_counter and is recreated; findings() is replaced in place, so its grants stay.
\o /dev/null
GRANT EXECUTE ON FUNCTION limit_runway_findings(numeric, interval) TO lr_up;
\o
ALTER EXTENSION pg_limit_runway UPDATE;
SELECT is((SELECT extversion FROM pg_extension WHERE extname = 'pg_limit_runway'), '0.10.0',
          'ALTER EXTENSION UPDATE reaches the version the control file declares, through 0.9.1');
SELECT ok(has_function_privilege('lr_up', 'limit_runway_findings(numeric,interval)', 'EXECUTE'),
          '0.9.1 and 0.10.0 replace findings() in place, so a grant on it survives');
SELECT ok(pg_get_functiondef('limit_runway_keys(boolean)'::regprocedure) LIKE '%not_counter%'
          AND pg_get_functiondef('limit_runway_findings(numeric,interval)'::regprocedure) LIKE '%not_counter IS NULL%',
          'the update installs the not-a-counter rule in keys() and in findings()');

-- ---------------------------------------------------------------- 0.9.1 -> 0.10.0
-- Three helpers are new; findings(), both samplers and command_row() keep their row types.
SELECT ok(pg_get_functiondef('limit_runway_findings(numeric,interval)'::regprocedure) LIKE '%limit_runway_lock_table()%'
          AND pg_get_functiondef('limit_runway_sample_connections(timestamptz)'::regprocedure) LIKE '%''notify queue''%'
          AND pg_get_functiondef('limit_runway_sample(timestamptz)'::regprocedure) LIKE '%''toast values''%',
          'the update installs the four new kinds in findings() and both samplers');
SELECT ok(has_function_privilege('public', 'limit_runway_lock_table()', 'EXECUTE')
          AND has_function_privilege('public', 'limit_runway_notify_queue()', 'EXECUTE')
          AND has_function_privilege('public', 'limit_runway_toast_values(regclass,boolean)', 'EXECUTE'),
          'the three new helpers keep the default EXECUTE, as the other helpers do: findings() calls them with its caller''s rights');
SELECT ok(NOT has_function_privilege('public', 'limit_runway_sample_connections(timestamptz)', 'EXECUTE'),
          'the minute sampler stays closed to PUBLIC after the update');

SELECT * FROM finish();
ROLLBACK;
