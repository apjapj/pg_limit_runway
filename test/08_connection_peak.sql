-- test/08_connection_peak.sql (0.8.0): connection headroom as a peak over the window.
--
-- limit_runway_sample_connections() records connection counts in limit_runway_history, and
-- limit_runway_findings() reports the highest over limit_runway.peak_window. A storm cannot be built
-- inside one transaction, so the peaks here are history rows laid down at chosen instants, the same
-- way test/02 lays down a series; scenarios/s22 runs a real one. All of it rolls back.
\set ON_ERROR_STOP 1
\set QUIET 1
\o /dev/null
SET client_min_messages = warning;
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap;
CREATE EXTENSION IF NOT EXISTS pg_limit_runway;
\o
SELECT plan(16);

\o /dev/null
CREATE ROLE lr_pk_app LOGIN CONNECTION LIMIT 10;
DELETE FROM limit_runway_history WHERE kind = 'connections';
\o

-- ---------------------------------------------------------------- no samples: the count now, as before
SELECT is((SELECT count(*)::int FROM limit_runway_findings() WHERE object = 'role lr_pk_app'), 0,
          'no samples and nobody connected: 0 of 10 is below min_used, so no row');
SELECT is((SELECT state FROM limit_runway_findings(0) WHERE object = 'role lr_pk_app'), 'current, not a peak',
          'with min_used 0 and no samples, the row is the count now, worded as before 0.8.0');
SELECT ok((SELECT "then" FROM limit_runway_findings(0) WHERE object = 'role lr_pk_app')::text
            LIKE '%schedule limit_runway_sample_connections() every minute%',
          'and it says how to get a peak');

-- ---------------------------------------------------------------- a peak in the window
\o /dev/null
INSERT INTO limit_runway_history (sampled_at, kind, object, position, limit_value, epoch) VALUES
  (now() - interval '3 days', 'connections', 'role lr_pk_app', 8, 10, 0),
  (now() - interval '1 day',  'connections', 'role lr_pk_app', 6, 10, 0),
  (now() - interval '9 days', 'connections', 'role lr_pk_app', 10, 10, 0);
\o
SELECT is((SELECT state FROM limit_runway_findings() WHERE object = 'role lr_pk_app'), 'peak',
          'a sample of 8 three days ago: state peak');
SELECT is((SELECT current_value FROM limit_runway_findings() WHERE object = 'role lr_pk_app'), 8::numeric,
          'the peak is the highest sample in the 7-day window; the 10 nine days ago is outside it');
SELECT is((SELECT used_fraction FROM limit_runway_findings() WHERE object = 'role lr_pk_app'), 0.8::numeric,
          'the share is the peak against the limit');
SELECT is((SELECT rank_class FROM limit_runway_findings() WHERE object = 'role lr_pk_app'), 4,
          'a peak below the limit is class 4');
SELECT ok((SELECT detail FROM limit_runway_findings() WHERE object = 'role lr_pk_app')
            LIKE '8 of 10 connections at the peak over the last 7 days (%), 0 in use now',
          'the detail gives the peak, the window, when, and the count now');

SET LOCAL limit_runway.peak_window = '14 days';
SELECT is((SELECT current_value FROM limit_runway_findings() WHERE object = 'role lr_pk_app'), 10::numeric,
          'limit_runway.peak_window widens the window: the 10 of 10 nine days ago counts');
SELECT ok((SELECT detail FROM limit_runway_findings() WHERE object = 'role lr_pk_app') LIKE '%new sessions were refused at the peak',
          'a peak at the limit says sessions were refused then');
RESET limit_runway.peak_window;

-- A value that is not a positive interval does not fail the call (audit LR-4).
SET LOCAL limit_runway.peak_window = 'a fortnight';
SELECT is((SELECT current_value FROM limit_runway_findings() WHERE object = 'role lr_pk_app'), 8::numeric,
          'a peak_window that is not an interval falls back to 7 days instead of failing the call');
SELECT ok((SELECT "then" FROM limit_runway_findings() WHERE object = 'role lr_pk_app')::text LIKE '%not a positive interval%',
          'and the row says the setting was not used');
RESET limit_runway.peak_window;

-- A limit lowered since the peak: the share is capped at 100%, and the then says why.
\o /dev/null
ALTER ROLE lr_pk_app CONNECTION LIMIT 5;
\o
SELECT is((SELECT used_fraction FROM limit_runway_findings() WHERE object = 'role lr_pk_app'), 1::numeric,
          'a peak of 8 against a lowered limit of 5 is 100%, never more');
SELECT ok((SELECT "then" FROM limit_runway_findings() WHERE object = 'role lr_pk_app')::text LIKE '%the limit was lowered since%',
          'and the then names the lowered limit');

-- ---------------------------------------------------------------- the sampler
\o /dev/null
DELETE FROM limit_runway_history WHERE kind = 'connections';
CREATE TEMP TABLE s1 AS SELECT * FROM limit_runway_sample_connections(date_trunc('hour', now()) + interval '1 minute');
CREATE TEMP TABLE s2 AS SELECT * FROM limit_runway_sample_connections(date_trunc('hour', now()) + interval '2 minutes');
\o
SELECT ok((SELECT sampled FROM s1 WHERE kind = 'connections') >= 2 AND (SELECT sampled FROM s2 WHERE kind = 'connections') = 0,
          'the first sample of the hour writes every limit (server and role); a second with nothing higher writes none');

-- Without pg_read_all_stats it records nothing and says not established.
\o /dev/null
CREATE ROLE lr_pk_sampler;
GRANT SELECT, INSERT ON limit_runway_history TO lr_pk_sampler;
GRANT EXECUTE ON FUNCTION limit_runway_sample_connections(timestamptz) TO lr_pk_sampler;
SET LOCAL ROLE lr_pk_sampler;
CREATE TEMP TABLE s3 AS SELECT * FROM limit_runway_sample_connections(date_trunc('hour', now()) + interval '3 minutes');
RESET ROLE;
\o
SELECT ok((SELECT sampled = 0 AND not_established = 1 FROM s3 WHERE kind = 'connections'),
          'without pg_read_all_stats the sampler writes nothing and returns not_established 1');

SELECT * FROM finish();
ROLLBACK;
