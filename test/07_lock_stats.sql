-- test/07_lock_stats.sql: the optional PostgreSQL 19 lock statistics finding, safe on 14 to 18.
--
-- PostgreSQL 19 adds pg_stat_lock, cluster-wide per lock type. The extension reads it only when the
-- major is 19 or later and the view exists; on 14 to 18 the view is absent and nothing is read.
-- The forced fixture touches 200 relations in one transaction in a second session, past the
-- per-backend fast-path slots on a default 19 server. Its temporary tables disappear when it
-- disconnects, and the stats reset at the start and end keeps this file from leaking a lock finding
-- into later tests or scenarios. All database objects are rolled back.
\set ON_ERROR_STOP 1
\set QUIET 1
\o /dev/null
SET client_min_messages = warning;
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap;
CREATE EXTENSION IF NOT EXISTS pg_limit_runway;
\o
SELECT plan(8);

CREATE EXTENSION IF NOT EXISTS dblink;

-- A second session is the workload. Build the fixture in one committed transaction and commit it,
-- so the lock transaction below is a real second transaction against existing relations. The schema
-- is dropped again after the snapshot. The test transaction itself stays open and rolls back.
DO $do$
DECLARE
  c text := 'dbname=' || current_database() || ' user=' || current_user;
  make_sql text := $q$
    BEGIN;
    DROP SCHEMA IF EXISTS lr_lock_fixture CASCADE;
    CREATE SCHEMA lr_lock_fixture;
    DO $x$ BEGIN
      FOR i IN 1..200 LOOP
        EXECUTE format('CREATE TABLE lr_lock_fixture.t%s(id int)', lpad(i::text, 3, '0'));
      END LOOP;
    END $x$;
    COMMIT;
  $q$;
BEGIN
  PERFORM dblink_connect('locks', c);
  PERFORM dblink_exec('locks', make_sql);
  PERFORM dblink_disconnect('locks');
END $do$;

DO $do$ BEGIN
  IF current_setting('server_version_num')::int >= 190000
     AND to_regclass('pg_catalog.pg_stat_lock') IS NOT NULL THEN
    EXECUTE 'SELECT pg_stat_reset_shared(''lock'')';
    PERFORM pg_stat_clear_snapshot();
  END IF;
END $do$;

DO $do$
DECLARE
  c text := 'dbname=' || current_database() || ' user=' || current_user;
  lock_sql text := $q$
    BEGIN;
    DO $y$ DECLARE t text; BEGIN
      SELECT string_agg(format('lr_lock_fixture.t%s', lpad(i::text, 3, '0')), ',')
        INTO t FROM generate_series(1,200) i;
      EXECUTE 'LOCK TABLE ' || t || ' IN ACCESS SHARE MODE';
    END $y$;
    COMMIT;
  $q$;
BEGIN
  PERFORM dblink_connect('locks', c);
  PERFORM dblink_exec('locks', lock_sql);
  PERFORM dblink_disconnect('locks');
END $do$;

CREATE TEMP TABLE lf AS SELECT * FROM limit_runway_findings(0);
CREATE TEMP TABLE lt AS SELECT * FROM limit_runway_text(0);

DO $do$
DECLARE c text := 'dbname=' || current_database() || ' user=' || current_user;
BEGIN
  PERFORM dblink_connect('locks', c);
  PERFORM dblink_exec('locks', 'DROP SCHEMA IF EXISTS lr_lock_fixture CASCADE');
  PERFORM dblink_disconnect('locks');
  PERFORM pg_sleep(0.5);
END $do$;

DO $do$ BEGIN
  IF current_setting('server_version_num')::int >= 190000
     AND to_regclass('pg_catalog.pg_stat_lock') IS NOT NULL THEN
    EXECUTE 'SELECT pg_stat_reset_shared(''lock'')';
    PERFORM pg_stat_clear_snapshot();
  END IF;
END $do$;

CREATE TEMP TABLE lf_after AS SELECT * FROM limit_runway_findings(0);

SELECT ok(CASE WHEN current_setting('server_version_num')::int >= 190000
               THEN to_regclass('pg_catalog.pg_stat_lock') IS NOT NULL
               ELSE to_regclass('pg_catalog.pg_stat_lock') IS NULL END,
          'pg_stat_lock exists only on PostgreSQL 19 or later');

SELECT is((SELECT count(*)::int FROM lf WHERE kind = 'locks'),
          CASE WHEN current_setting('server_version_num')::int >= 190000 THEN 1 ELSE 0 END,
          'a forced fast-path overflow produces one lock finding on 19 and none on 14 to 18');

SELECT ok(CASE WHEN current_setting('server_version_num')::int >= 190000
               THEN EXISTS (SELECT 1 FROM lf
                              WHERE kind = 'locks' AND object = 'server'
                                AND state = 'fast-path overflow'
                                AND rank_class = 4 AND rank_label = 'observed pressure'
                                AND current_value > 0 AND limit_value IS NULL
                                AND used_fraction IS NULL)
               ELSE NOT EXISTS (SELECT 1 FROM lf WHERE kind = 'locks') END,
          'the finding has the shared severity and shape: observed pressure, current value, no fraction');

SELECT ok(CASE WHEN current_setting('server_version_num')::int >= 190000
               THEN (SELECT detail LIKE '%fast-path slot%'
                            AND detail LIKE '%max_locks_per_transaction%'
                            AND detail LIKE '%wait_time%'
                            AND "then"[1] LIKE '%max_locks_per_transaction%'
                       FROM lf WHERE kind = 'locks')
               ELSE true END,
          'its detail names max_locks_per_transaction as the lever and carries the wait counters');

SELECT is((SELECT count(*)::int FROM limit_runway_command_row(4, 'locks', 'server', NULL, NULL, NULL)),
          0, 'the observed lock pressure row has no automatic command');

SELECT is((SELECT count(*)::int FROM limit_runway_command(0) WHERE kind = 'locks'),
          0, 'the command list leaves the lock observation out');

SELECT ok(CASE WHEN current_setting('server_version_num')::int >= 190000
               THEN (SELECT count(*)::int FROM lt AS t(txt)
                      WHERE txt LIKE '%[observed pressure] locks server:%'
                        AND txt LIKE '%max_locks_per_transaction%') = 1
               ELSE NOT EXISTS (SELECT 1 FROM lt AS t(txt)
                                 WHERE txt LIKE '%locks server:%') END,
          'the text reader renders the observation on 19 and nothing on 14 to 18');

SELECT is((SELECT count(*)::int FROM lf_after WHERE kind = 'locks'),
          0, 'resetting the lock statistics clears the finding, and no lock row exists on 14 to 18');

SELECT * FROM finish();
ROLLBACK;
