/* pg_limit_runway--0.10.0.sql
 *
 * Which hard limit will we hit next, and when?
 *
 * 0.10.0 watches four more hard limits:
 *   lock table     server  the shared lock table (max_locks_per_transaction x (max_connections +
 *                          background processes + max_prepared_transactions) entries), as a peak from
 *                          the per-minute sampler. Before 19 a full table borrows spare shared memory
 *                          and fails later; on 19 the size is fixed. Names the process holding most.
 *   notify queue   server  pg_notification_queue_usage(), as a peak. A full queue makes every COMMIT
 *                          that sent NOTIFY fail. Names a listener that is not reading, or one idle in
 *                          a transaction, where pg_read_all_stats allows; the server log names it too.
 *   toast values   table   value IDs used in one TOAST table against 4,294,950,912, an estimate: chunks
 *                          from reltuples, values per chunk from ten small TID-range reads (no scan,
 *                          no TABLESAMPLE). Tables whose TOAST holds under 1% of the IDs are skipped.
 *   columns        table   relnatts against 1600, dropped columns included: they keep their numbers
 *                          until the table is rewritten by a copy, not by VACUUM FULL.
 * limit_runway_sample_connections() now returns three rows (connections, lock table, notify queue) and
 * limit_runway_sample() one more (toast values). Three helpers are new and open to PUBLIC like the
 * others: limit_runway_lock_table(), limit_runway_notify_queue(), limit_runway_toast_values().
 *
 *
 * 0.9.1
 *
 * 0.9.1 stops a false alarm in the 0.9.0 key check. 0.9.0 read every integer column of a primary key
 * or unique index that has no sequence as a counter the application numbers, and reported it once its
 * highest value passed half its type's maximum. Two kinds of column are not counters, and a column
 * that holds a hash, such as a pg_stat_statements queryid, has a highest value near the bigint
 * maximum from its first rows:
 *   a later column of a composite key, such as id in (tenant_id, id): the key is the combination, so
 *     this column need not rise at all, and its highest value says nothing about running out;
 *   a key column whose values are spread like a hash, random or time-based number: the four highest
 *     distinct values lie far apart and unevenly, and the table holds far fewer rows than the range
 *     between its lowest and highest value.
 * The leading column of a composite key is still read, with the same spread rule over its distinct
 * values, so a partitioned table's application-numbered id in (id, created_at) is still dated.
 * Neither is a finding or sampled now; limit_runway_unwatched() lists each with the reason. A key the
 * application counts up, however close to its limit, is still reported: its highest values lie close
 * together, or the rows fill most of its range.
 *
 *
 * 0.9.0
 *
 * 0.9.0 stops dating a limit from too little history. 0.8.0 gave a projected date from any two samples,
 * and in a lab two samples taken two seconds apart dated a limit "tomorrow", which the alerts then
 * ranked as under a day. No date is given now until the samples behind a slope span
 * limit_runway.min_span (default 1 day); until then a finding goes by the share of the limit used, and
 * its detail says when its first date can come. Every path that gives a date reads the same rule:
 * limit_runway_findings(), the view, limit_runway_text(), the alerts, the commands' tiers and
 * limit_runway_rate(), whose rate_source is 'too short' meanwhile.
 *
 * limit_runway_findings() gains three columns after from_date: rate_span, the time the samples behind
 * a projected date cover; observed_at, when current_value was read; read_via, how a value that needs a
 * table read was read. And four kinds of limit are new:
 *   key                    an integer primary-key or unique column the application numbers (no
 *                          sequence), read through the end of the btree index that leads with it; one
 *                          not-established row per key that has no such index or no grant
 *   relation size          a table, index, materialized view or TOAST table against 2^32 - 1 blocks
 *                          (32 TB at 8 kB), each partition on its own
 *   replication slots,     server-wide counts against max_replication_slots, max_wal_senders and
 *   wal senders,           max_prepared_transactions, object 'server'
 *   prepared transactions
 * limit_runway_sample() records keys and relation sizes from the same threshold as sequences.
 * Existing kinds and object names are unchanged.
 *
 *
 * 0.8.0
 *
 * 0.8.0 reports connection headroom as a peak and dates idle slots. limit_runway_sample_connections(),
 * meant to run every minute, records client connection counts for the server and for every role and
 * database with a limit, and limit_runway_findings() reports the highest of them over
 * limit_runway.peak_window (default 7 days) as state 'peak', where it used to report only the count
 * at the moment it ran. Without samples the row is the count now, as before. On PostgreSQL 18 and
 * later an inactive slot that idle_replication_slot_timeout will invalidate gets that date, and an
 * invalidated slot names its invalidation_reason (17 and later). limit_runway_sequences() no longer
 * deparses every DEFAULT in the database for every sequence: with 2000 serial tables a call of
 * limit_runway_findings() went from about 30 s to under 1 s on a shared 4-CPU host, output unchanged.
 * Every function now runs with search_path = pg_catalog, pg_temp, so a caller whose search_path puts
 * a writable schema ahead of pg_catalog cannot shadow what the bodies call.
 * No row type, view or existing grant changes over 0.7.3.
 *
 *
 * 0.7.3 adds the optional PostgreSQL 19 lock fast-path overflow finding to limit_runway_findings():
 * on 19 or later it reads pg_stat_lock and reports a locks / server row when fastpath_exceeded is
 * non-zero since stats_reset. PostgreSQL 14 to 18 never read the view. No row type, view or grant
 * changes over 0.7.2.
 *
 *
 * 0.6.0 lists the integer keys that have no sequence to watch. A primary-key or unique-index column
 * with no owned sequence and no nextval() default cannot be sampled cheaply, and 0.5.2 skipped it in
 * silence. limit_runway_unwatched() reports those columns by name, with the key kind and the reason,
 * so a gap is visible rather than reading as coverage. Catalog only; no table is scanned.
 *
 *
 * 0.5.2 reads composite foreign keys. The finder joined conkey[1] to confkey[1] and filtered
 * cardinality(conkey) = 1, so a multi-column key was skipped in silence: an int4 child column
 * referencing a bigint parent column produced no finding at all. Both the finder and the sampler
 * now unnest the key pair by pair, so each int4-to-bigint pair is its own finding and an
 * int4-to-int4 pair is still not one. No output column changes, so both functions are replaced
 * with CREATE OR REPLACE and grants survive. See pg_limit_runway--0.5.1--0.5.2.sql.
 *
 *
 * What will break next: every hard limit in a PostgreSQL database, and the date each one is reached.
 *
 * 0.5.0 adds the two escalation keys of the shared pg_incident_watch contract to the alerting
 * payload, `level` and `previous_level`, and sends an escalation as `alerting` rather than the
 * reserved `escalated`. Both functions change with CREATE OR REPLACE, so grants and comments
 * survive; no signature, returned column or table changes. See pg_limit_runway--0.4.1--0.5.0.sql.
 *
 * 0.4.1 is a fix to the Act stage's quoting. The finding carries its object already quoted, because
 * the finder builds it with %I; limit_runway_command_row() split that object on '.' and then applied
 * %I to each part, so any name that needed quoting came back double-quoted: "lr C"."Mixed Table".id
 * became """lr C"""."""Mixed Table""".id, a statement naming an object that does not exist, against
 * the first rule in docs/act.md. The derivation now recovers the names with parse_ident() and quotes
 * each exactly once, and the partition name is quoted as one identifier with its date suffix inside,
 * rather than the suffix falling outside the quotes. The xid note also says VACUUM needs no
 * transaction block, which the psql \gexec path would otherwise hide.
 *
 * No row type changes, so the update path is one CREATE OR REPLACE body and its comment, with no
 * DROP and no grant to restate. The 0.4.0 objects are otherwise byte-identical here, so an
 * installation updated from 0.4.0 runs pg_limit_runway--0.4.0--0.4.1.sql, and one from 0.3.0 runs the
 * two update scripts in order.
 *
 * The SQL surface through 0.3.0 is described in pg_limit_runway--0.3.0.sql, and the Act stage as it
 * stood through 0.4.0 in pg_limit_runway--0.4.0.sql.
 */
\echo Use "CREATE EXTENSION pg_limit_runway" to load this file. \quit

DO $floor$
BEGIN
  IF current_setting('server_version_num')::int < 140000 THEN
    RAISE EXCEPTION 'pg_limit_runway needs PostgreSQL 14 or later; this is %', current_setting('server_version');
  END IF;
END
$floor$;

-- ---------------------------------------------------------------- the history (0.2)
-- One narrow row per limit per sample (docs/history.md). position and limit_value are in the same unit
-- per kind: calls of nextval() for a sequence, a value for a foreign key, an age for xid and multixact,
-- bytes for a slot. epoch counts breaks in the series: the sampler starts a new one whenever the
-- position falls or the limit changes, and a rate is only ever fitted within one.
CREATE TABLE @extschema@.limit_runway_history (
  sampled_at   timestamptz NOT NULL,
  kind         text        NOT NULL,
  object       text        NOT NULL,
  position     numeric     NOT NULL,
  limit_value  numeric     NOT NULL,
  epoch        int         NOT NULL DEFAULT 0,
  PRIMARY KEY (kind, object, sampled_at)
);
-- Pruning reads by time across every key, which the primary key cannot serve.
CREATE INDEX limit_runway_history_sampled_at_idx ON @extschema@.limit_runway_history (sampled_at);

COMMENT ON TABLE @extschema@.limit_runway_history IS
  'Samples written by limit_runway_sample(), one row per limit per sample. Read through '
  'limit_runway_findings() and the view, which fit a rate within the newest epoch only.';

-- The samples are the user's data, not the extension's, so pg_dump keeps them.
SELECT pg_catalog.pg_extension_config_dump('@extschema@.limit_runway_history', '');

-- ---------------------------------------------------------------- every sequence, counted in calls
-- The one place a sequence's position is read and counted, so that limit_runway_findings() and
-- limit_runway_sample() cannot disagree about what "calls left" means. Counted in calls of nextval(),
-- from the value the next call hands out, in steps of the increment (rate.md, and a truth table of 32
-- shapes measured on 14 and 18). The position is read from the sequence itself, because pg_sequences
-- hides it until the first call and so misses setval(..., false). A sequence this role cannot read, or
-- that is locked past lock_timeout, comes back with readable or locked set and no figures, never with
-- a figure that looks like an answer.
CREATE FUNCTION @extschema@.limit_runway_sequences()
RETURNS TABLE (
  object      text,
  seq_schema  name,
  seq_name    name,
  inc         bigint,
  seqmax      bigint,
  seqmin      bigint,
  seqcycle    boolean,
  tbl_schema  name,
  tbl_name    name,
  tbl_oid     oid,
  attname     name,
  attnum      smallint,
  coltype     text,
  colmax      numeric,
  readable    boolean,
  locked      boolean,
  nv          numeric,
  cur         numeric,
  step        numeric,
  eff         numeric,
  nleft       numeric,
  total       numeric,
  wraps       boolean,
  frac        numeric,
  -- The column whose DEFAULT calls nextval() on this sequence, when no dependency ties the two
  -- together. Non-null only in that case, because a DEFAULT is not a link: see the detection
  -- join below, and docs/rate.md.
  dflt_object text,
  dflt_coltype text
)
LANGUAGE plpgsql STABLE
-- 0.8.0: a pinned search_path, so no caller's schema can shadow an operator or function here.
SET search_path = pg_catalog, pg_temp
-- 0.9.1: no JIT. Its catalog queries are estimated costly on a large catalog, and compiling them
-- took 0.6 s each on 20,000 tables, longer than running them.
SET jit = off
SET lock_timeout = '1s'
AS $fn$
#variable_conflict use_column
DECLARE
  q       record;
  b       record;
  colmin  numeric;
  lv      numeric;
  called  boolean;
  lvmap   jsonb := '{}';
  part    jsonb;
  budget  numeric := greatest(current_setting('max_locks_per_transaction')::numeric,
                              current_setting('max_locks_per_transaction')::numeric
                                * (current_setting('max_connections')::numeric
                                   + current_setting('max_prepared_transactions')::numeric) / 10);
BEGIN
  -- 0.9.1: every readable sequence's last_value and is_called, read in batches of one statement each,
  -- at most a quarter of the lock budget and 500 sequences, rolled back once read so the locks go.
  -- One statement per sequence was 2 to 4 s on 20,000 serial tables. A batch that fails (a sequence
  -- locked or dropped) leaves its sequences to be read one at a time below.
  FOR b IN
    SELECT string_agg(format('SELECT %s::text AS o, last_value::numeric AS lv, is_called FROM %I.%I',
                             x.oid, x.nspname, x.relname), ' UNION ALL ') AS q
      FROM (SELECT s.oid, sn.nspname, s.relname,
                   (row_number() OVER (ORDER BY s.oid) - 1)
                     / greatest(10, least(500, floor(budget / 4)))::int AS g
              FROM pg_class s JOIN pg_namespace sn ON sn.oid = s.relnamespace
             WHERE s.relkind = 'S' AND sn.nspname NOT IN ('pg_catalog', 'information_schema')
               AND NOT pg_is_other_temp_schema(sn.oid)
               -- CASE, so the sequence privilege is asked only of a sequence, whatever order the planner picks
               AND CASE WHEN s.relkind = 'S' THEN has_schema_privilege(sn.oid, 'USAGE')
                                                  AND has_sequence_privilege(s.oid, 'SELECT') END) x
     GROUP BY x.g
  LOOP
    part := NULL;
    BEGIN
      EXECUTE 'SELECT jsonb_object_agg(o, jsonb_build_array(lv, is_called)) FROM (' || b.q || ') z' INTO part;
      RAISE SQLSTATE 'LR901';
    EXCEPTION WHEN SQLSTATE 'LR901' THEN lvmap := lvmap || coalesce(part, '{}');
              WHEN lock_not_available OR undefined_table OR insufficient_privilege THEN NULL;
    END;
  END LOOP;
  FOR q IN
    SELECT s.oid AS q_oid, sn.nspname AS q_seq_schema, s.relname AS q_seq_name, sq.seqincrement AS q_inc,
           sq.seqmax AS q_seqmax, sq.seqmin AS q_seqmin, sq.seqcycle AS q_seqcycle,
           tn.nspname AS q_tbl_schema, t.relname AS q_tbl_name, t.oid AS q_tbl_oid,
           a.attname AS q_attname, a.attnum AS q_attnum, a.atttypid AS q_atttypid,
           format_type(a.atttypid, a.atttypmod) AS q_coltype,
           (has_schema_privilege(sn.oid, 'USAGE')
            AND has_sequence_privilege(s.oid, 'SELECT')) AS q_can_read,
           dl.d_object AS q_d_object, dl.d_coltype AS q_d_coltype
      FROM pg_class s
      JOIN pg_namespace sn  ON sn.oid = s.relnamespace
      JOIN pg_sequence sq   ON sq.seqrelid = s.oid
      LEFT JOIN pg_depend d ON d.objid = s.oid AND d.classid = 'pg_class'::regclass
                           AND d.refclassid = 'pg_class'::regclass AND d.deptype IN ('a', 'i')
      LEFT JOIN pg_class t       ON t.oid = d.refobjid
      LEFT JOIN pg_namespace tn  ON tn.oid = t.relnamespace
      LEFT JOIN pg_attribute a   ON a.attrelid = t.oid AND a.attnum = d.refobjsubid
     -- A column DEFAULT nextval() is NOT a dependency, so a sequence wired that way has no
     -- pg_depend row and its column is invisible above. This finds that column so the finding can
     -- say the limit is unknown, rather than print the sequence's own MAXVALUE as if it were the
      -- limit. It cannot raise: nothing here resolves a name on the caller's behalf, and the
      -- condition below says why that matters (s18 caught the first version doing it).
     LEFT JOIN LATERAL (
       SELECT format('%I.%I.%I', dn.nspname, dc.relname, da.attname) AS d_object,
              format_type(da.atttypid, NULL) AS d_coltype
         FROM pg_attrdef ad
         JOIN pg_class     dc ON dc.oid = ad.adrelid
         JOIN pg_namespace dn ON dn.oid = dc.relnamespace
         JOIN pg_attribute da ON da.attrelid = ad.adrelid AND da.attnum = ad.adnum
        -- Only for a sequence with no owning column, which is the only case that reads dl. As a
        -- condition on the outer row the planner makes it a one-time filter, so the scan below is
        -- skipped for every owned sequence. Without it each sequence deparsed every DEFAULT in the
        -- database: 2000 serial tables were four million pg_get_expr() calls and about 15 to 30 s
        -- per call of limit_runway_findings() (0.8.0, audit LR-2).
        WHERE a.attname IS NULL
          AND da.atttypid IN ('int2'::regtype, 'int4'::regtype, 'int8'::regtype)
          -- Two DE-PARSED strings compared, NOT a ::regclass cast on the stored default. That cast resolves
          -- a name, and resolving a name checks the caller's privileges: for a role without USAGE on the
          -- sequence's schema it raised "permission denied for schema" and took the whole function down.
          -- s18 asserts that a role without grants gets "not established" rather than an error, and it
          -- caught exactly that. Both sides here are deparsed under the same search_path, so they agree
          -- about qualification.
          -- 0.9.1: deparsed with no relation (0), as a nextval() default names none of its columns:
          -- pg_get_expr(adbin, adrelid) opens the table and holds its lock to the end of the call, one
          -- lock per table with a DEFAULT. A generated column's expression does name columns, and is
          -- never a nextval() default, so it is not deparsed at all.
          AND CASE WHEN da.attgenerated = '' THEN pg_get_expr(ad.adbin, 0) END = format('nextval(%L::regclass)', s.oid::regclass::text)
        ORDER BY dn.nspname, dc.relname, da.attnum
        LIMIT 1
     ) dl ON true
     WHERE s.relkind = 'S' AND sn.nspname NOT IN ('pg_catalog', 'information_schema')
       AND NOT pg_is_other_temp_schema(sn.oid)
     ORDER BY sn.nspname, s.relname   -- so the names listed in a not-established row are the same each call
  LOOP
    seq_schema := q.q_seq_schema; seq_name := q.q_seq_name; inc := q.q_inc; seqmax := q.q_seqmax;
    seqmin := q.q_seqmin; seqcycle := q.q_seqcycle; tbl_schema := q.q_tbl_schema; tbl_name := q.q_tbl_name;
    tbl_oid := q.q_tbl_oid; attname := q.q_attname; attnum := q.q_attnum; coltype := q.q_coltype;
    -- Only meaningful when there is no dependency: if a column owns the sequence, the dependency
    -- is the answer and a default pointing elsewhere would be noise.
    dflt_object  := CASE WHEN q.q_attname IS NULL THEN q.q_d_object  END;
    dflt_coltype := CASE WHEN q.q_attname IS NULL THEN q.q_d_coltype END;
    colmax := CASE q.q_atttypid WHEN 'int2'::regtype THEN 32767 WHEN 'int4'::regtype THEN 2147483647
                                WHEN 'int8'::regtype THEN 9223372036854775807 END;
    colmin := CASE q.q_atttypid WHEN 'int2'::regtype THEN -32768 WHEN 'int4'::regtype THEN -2147483648
                                WHEN 'int8'::regtype THEN -9223372036854775808 END;
    -- A sequence no column owns (s3_desc) is reported under its own name, against its own limits.
    object := CASE WHEN q.q_attname IS NULL THEN format('%I.%I', q.q_seq_schema, q.q_seq_name)
                   ELSE format('%I.%I.%I', q.q_tbl_schema, q.q_tbl_name, q.q_attname) END;
    readable := q.q_can_read; locked := false;
    nv := NULL; cur := NULL; step := NULL; eff := NULL; nleft := NULL; total := NULL; wraps := NULL; frac := NULL;
    IF readable AND lvmap ? q.q_oid::text THEN
      lv := (lvmap -> q.q_oid::text ->> 0)::numeric;
      called := (lvmap -> q.q_oid::text ->> 1)::boolean;
    ELSIF readable THEN
      BEGIN
        EXECUTE format('SELECT last_value, is_called FROM %I.%I', q.q_seq_schema, q.q_seq_name) INTO lv, called;
        RAISE SQLSTATE 'LR901';   -- 0.9.1: roll this block back, so its locks go now; the values read stay
      EXCEPTION WHEN SQLSTATE 'LR901' THEN NULL;
                WHEN lock_not_available THEN locked := true;
      END;
    END IF;
    IF readable AND NOT locked THEN
      nv := CASE WHEN called THEN lv + inc ELSE lv END;
      cur := nv - inc;
      step := abs(inc);
      IF inc > 0 THEN
        eff := least(seqmax, coalesce(colmax, seqmax));
        nleft := CASE WHEN nv > eff THEN 0 ELSE floor((eff - nv) / step) + 1 END;
        total := floor((eff - seqmin) / step) + 1;
        wraps := seqcycle AND eff = seqmax;   -- a column narrower than the sequence fails before the wrap
      ELSE
        eff := greatest(seqmin, coalesce(colmin, seqmin));
        nleft := CASE WHEN nv < eff THEN 0 ELSE floor((nv - eff) / step) + 1 END;
        total := floor((seqmax - eff) / step) + 1;
        wraps := seqcycle AND eff = seqmin;
      END IF;
      frac := 1 - least(nleft, total) / total;
    END IF;
    RETURN NEXT;
  END LOOP;
END
$fn$;

COMMENT ON FUNCTION @extschema@.limit_runway_sequences() IS
  'Every sequence this database holds, with its position counted in calls of nextval(): the next '
  'value, calls left and calls in its whole range, against the tighter of its own limits and its '
  'column''s. Shared by limit_runway_findings() and limit_runway_sample(). A sequence the caller '
  'cannot read, or that is locked, has readable or locked set and no figures.';

-- ---------------------------------------------------------------- keys without a sequence (0.9.0)
-- An integer primary-key or unique column with no owned sequence and no nextval() default is numbered
-- by the application, and 0.8.0 only listed it in limit_runway_unwatched(). Its highest value is one
-- leaf page away when a valid, non-partial btree index leads with the column: ORDER BY ... DESC LIMIT 1
-- reads the end of that index, however large the table. Without such an index the read would be a
-- table scan, which a monitor does not do, so the key comes back with a reason instead of a value.
-- A partition is not listed on its own: its parent's key covers it, and reading the parent reads every
-- partition's index end. The one place these keys are found and read, so limit_runway_findings(),
-- limit_runway_sample() and limit_runway_unwatched() agree. With p_read false nothing is read and the
-- reasons come from the catalogs and the caller's grants alone.
CREATE FUNCTION @extschema@.limit_runway_keys(p_read boolean DEFAULT true)
RETURNS TABLE (
  object      text,
  tbl_oid     oid,
  tbl_schema  name,
  tbl_name    name,
  attname     name,
  key_kind    text,
  coltype     text,
  typmax      numeric,
  index_name  text,
  readable    boolean,
  max_value   numeric,
  read_at     timestamptz,
  reason      text,
  not_counter text
)
LANGUAGE plpgsql STABLE
SET search_path = pg_catalog, pg_temp
-- 0.9.1: no JIT. Its catalog queries are estimated costly on a large catalog, and compiling them
-- took 0.6 s each on 20,000 tables, longer than running them.
SET jit = off
SET lock_timeout = '1s'
AS $fn$
#variable_conflict use_column
DECLARE
  r       record;
  top     numeric[];
  lowest  numeric;
  nxt     numeric;
  gaps    numeric[];
  sampled text[] := '{}';
  cap     int;
  budget  numeric;
  n_read  int := 0;
  raw     text;
  tb      record;
BEGIN
  -- 0.9.1: each key's reads run in a block that is rolled back once the values are in hand, so its
  -- locks go at once instead of piling up to the end of the transaction. 0.9.0 kept them, and on a
  -- server with 20,000 tables one call took more locks than the shared lock table holds: "out of
  -- shared memory", for this call and for any other session needing a lock meanwhile. Two bounds
  -- remain. A key whose one read would lock more relations at once (a partitioned table's partitions
  -- and every index the planner opens) than a tenth of the lock table, and at least
  -- max_locks_per_transaction, is not read. And at most limit_runway.key_reads keys (default 1000)
  -- are read per call, riskiest first: keys already sampled, then int2, int4, int8, larger tables first.
  raw := current_setting('limit_runway.key_reads', true);
  cap := CASE WHEN raw ~ '^\s*[0-9]{1,9}\s*$' AND raw::int > 0 THEN raw::int ELSE 1000 END;
  -- 0.10.0: and none once the statement's time budget is spent (limit_runway_time_budget()).
  SELECT * INTO tb FROM @extschema@.limit_runway_time_budget();
  budget := greatest(current_setting('max_locks_per_transaction')::numeric,
                     current_setting('max_locks_per_transaction')::numeric
                       * (current_setting('max_connections')::numeric + current_setting('max_prepared_transactions')::numeric) / 10);
  IF p_read AND has_table_privilege('@extschema@.limit_runway_history', 'SELECT') THEN
    SELECT coalesce(array_agg(DISTINCT h.object), '{}') INTO sampled
      FROM @extschema@.limit_runway_history h WHERE h.kind = 'key';
  END IF;
  FOR r IN
    -- One row per integer column in a primary key or unique index. Included columns of a covering
    -- unique index are not key columns, hence the indnkeyatts bound; expression indexes are skipped
    -- because their key is not a column.
    -- 0.9.1: each key carries its width, the column's place in it and its column list. A column is
    -- taken from the key that tells most about it: a key of that column alone, else a composite key it
    -- leads (a partitioned table's (id, created_at), whose leading id is read, with the spread rule
    -- below over its distinct values), else the narrowest key it is a later column of, which is no
    -- counter: (tenant_id, id) numbers id per tenant, or not at all.
    WITH RECURSIVE key_cols AS (
      -- 0.9.1: the key's columns as numbers; their names are looked up only for the keys left at the end.
      SELECT con.conrelid, u.attnum, u.ord,
             CASE con.contype WHEN 'p' THEN 'primary key' ELSE 'unique constraint' END AS key_kind,
             cardinality(con.conkey) AS width, con.conkey::int2[] AS key_nums
        FROM pg_constraint con, unnest(con.conkey) WITH ORDINALITY AS u(attnum, ord)
       WHERE con.contype IN ('p', 'u')
      UNION ALL
      SELECT i.indrelid, kk.attnum, kk.ord, 'unique index', i.indnkeyatts::int,
             (i.indkey::int2[])[0:i.indnkeyatts - 1]
        FROM pg_index i
        CROSS JOIN LATERAL unnest(i.indkey::int2[]) WITH ORDINALITY AS kk(attnum, ord)
       WHERE i.indisunique AND i.indpred IS NULL AND i.indexprs IS NULL
         AND kk.ord <= i.indnkeyatts
    ),
    cols AS (
      SELECT DISTINCT ON (conrelid, attnum) conrelid, attnum, ord, key_kind, width, key_nums
        FROM key_cols
       ORDER BY conrelid, attnum, (width = 1) DESC, (ord = 1) DESC, width, (key_kind = 'primary key') DESC, key_kind
    ),
    -- 0.9.1: the candidates first, with every filter applied, so the partition walk and the lock count
    -- below run only for keys that can be read: on 20,000 serial tables, none.
    -- MATERIALIZED, so the cheap filters and the pg_depend test run before any DEFAULT is deparsed:
    -- left to the planner, it deparsed the DEFAULT of all 20,000 serial columns first.
    cand0 AS MATERIALIZED (
      SELECT kc.conrelid, kc.attnum, kc.ord, kc.key_kind, kc.width, kc.key_nums,
             c.relkind, c.reltuples, n.nspname, c.relname, a.attname, a.atttypid, a.attgenerated
        FROM cols kc
        JOIN pg_class c     ON c.oid = kc.conrelid
        JOIN pg_namespace n ON n.oid = c.relnamespace
        JOIN pg_attribute a ON a.attrelid = c.oid AND a.attnum = kc.attnum
     WHERE c.relkind IN ('r', 'p') AND NOT c.relispartition
       AND n.nspname NOT IN ('pg_catalog', 'information_schema', 'pg_toast')
       AND a.atttypid IN ('int2'::regtype, 'int4'::regtype, 'int8'::regtype)
       AND a.attnum > 0 AND NOT a.attisdropped
       -- An owned sequence, including an identity column, is watched by limit_runway_sequences().
       AND NOT EXISTS (
         SELECT 1
           FROM pg_depend d
           JOIN pg_class sq ON sq.oid = d.objid AND sq.relkind = 'S'
          WHERE d.classid = 'pg_class'::regclass
            AND d.refclassid = 'pg_class'::regclass
            AND d.refobjid = c.oid AND d.refobjsubid = a.attnum
            AND d.deptype IN ('a', 'i'))
    ),
    cand AS (
      SELECT k.* FROM cand0 k
       -- A nextval() default has no dependency, but the sequence path already watches it.
       -- 0.9.1: deparsed with no relation, so no table is locked (see limit_runway_sequences()), and
       -- only for the columns left after the filters above.
       WHERE NOT coalesce((SELECT CASE WHEN k.attgenerated = '' THEN pg_get_expr(ad.adbin, 0) END ILIKE 'nextval(%'
                             FROM pg_attrdef ad WHERE ad.adrelid = k.conrelid AND ad.adnum = k.attnum), false)
    ),
    -- 0.9.1: every relation under a partitioned table, from pg_inherits (pg_partition_tree() would lock
    -- each one), for the lock count of one read and the row estimate.
    tree AS (
      SELECT DISTINCT conrelid AS root, conrelid AS relid FROM cand
      UNION
      SELECT t.root, i.inhrelid FROM tree t JOIN pg_inherits i ON i.inhparent = t.relid
    ),
    cost AS (
      SELECT t.root, count(*) + sum((SELECT count(*) FROM pg_index ix WHERE ix.indrelid = t.relid)) AS locks,
             sum(greatest(tc.reltuples, 0)) AS rows_est, bool_or(tc.reltuples >= 0 AND tc.relkind <> 'p') AS counted
        FROM tree t JOIN pg_class tc ON tc.oid = t.relid
       GROUP BY t.root
    )
    SELECT format('%I.%I.%I', kc.nspname, kc.relname, kc.attname) AS obj,
           kc.conrelid AS relid, kc.nspname, kc.relname, kc.attname AS col, kc.attnum, kc.key_kind AS kk,
           kc.width, kc.ord AS key_ord,
           (SELECT string_agg(quote_ident(ka.attname), ', ' ORDER BY kn.ord)
              FROM unnest(kc.key_nums) WITH ORDINALITY AS kn(attnum, ord)
              JOIN pg_attribute ka ON ka.attrelid = kc.conrelid AND ka.attnum = kn.attnum) AS col_list,
           CASE WHEN kc.relkind = 'p' THEN CASE WHEN co.counted THEN co.rows_est ELSE -1 END
                ELSE kc.reltuples::numeric END AS est_rows,
           co.locks AS lock_cost,
           format_type(kc.atttypid, NULL) AS ct,
           CASE kc.atttypid WHEN 'int2'::regtype THEN 32767::numeric
                            WHEN 'int4'::regtype THEN 2147483647::numeric
                            ELSE 9223372036854775807::numeric END AS tmax,
           (SELECT ic.oid::regclass::text
              FROM pg_index i JOIN pg_class ic ON ic.oid = i.indexrelid JOIN pg_am am ON am.oid = ic.relam
             WHERE i.indrelid = kc.conrelid AND i.indkey[0] = kc.attnum AND am.amname = 'btree'
               AND i.indpred IS NULL AND i.indisvalid
             ORDER BY i.indisunique DESC, ic.relpages, ic.oid LIMIT 1) AS idx
      FROM cand kc
      JOIN cost co ON co.root = kc.conrelid
     -- Riskiest first, for the per-call cap: already sampled, then the narrowest type, then the most rows.
     ORDER BY (format('%I.%I.%I', kc.nspname, kc.relname, kc.attname) = ANY (sampled)) DESC, tmax,
              est_rows DESC, 1
  LOOP
    object := r.obj; tbl_oid := r.relid; tbl_schema := r.nspname; tbl_name := r.relname;
    attname := r.col; key_kind := r.kk; coltype := r.ct; typmax := r.tmax; index_name := r.idx;
    max_value := NULL; read_at := NULL; reason := NULL; not_counter := NULL;
    readable := has_schema_privilege(r.nspname, 'USAGE') AND has_column_privilege(r.relid, r.attnum, 'SELECT');
    IF r.width > 1 AND r.key_ord > 1 THEN
      -- 0.9.1: a later column of a composite key. The key is the combination, so this column may
      -- repeat, restart per leading value or hold a hash, and its highest value is no count of
      -- anything. Catalog only, so it is the same whether or not p_read.
      not_counter := format('a later column of the composite %s (%s), so its values need not rise; an id numbered this way is not watched',
                            r.kk, r.col_list);
    ELSIF r.idx IS NULL THEN
      reason := format('no valid btree index leads with %I, and the table is not scanned', r.col);
    ELSIF NOT readable THEN
      reason := format('this role cannot read %I.%I', r.nspname, r.relname);
    ELSIF p_read AND r.lock_cost > budget THEN
      reason := format('reading it would lock %s relations at once (its partitions and their indexes), over this call''s budget of %s',
                       r.lock_cost, round(budget));
    ELSIF p_read AND n_read >= cap THEN
      reason := format('not read in this call: limit_runway.key_reads is %s, and keys at more risk came first', cap);
    ELSIF p_read AND clock_timestamp() >= tb.deadline THEN
      -- 0.10.0: past limit_runway_time_budget(), the rest are left for a later call, as past key_reads.
      reason := format('not read in this call: limit_runway.time_budget (%s) was reached, and keys at more risk came first', tb.budget);
    ELSIF p_read THEN
      n_read := n_read + 1;
      top := '{}'; lowest := NULL;
      BEGIN
        -- The four highest distinct values and the lowest: one index descent each, so a leading column
        -- of a composite key that repeats a value a million times costs no more than a unique one.
        EXECUTE format('SELECT %I::numeric FROM %I.%I WHERE %I IS NOT NULL ORDER BY %I DESC LIMIT 1',
                       r.col, r.nspname, r.relname, r.col, r.col) INTO nxt;
        WHILE nxt IS NOT NULL AND cardinality(top) < 4 LOOP
          top := top || nxt;
          -- The bound is cast to the column's own type, so the comparison can use the index.
          EXECUTE format('SELECT %I::numeric FROM %I.%I WHERE %I < $1::%s ORDER BY %I DESC LIMIT 1',
                         r.col, r.nspname, r.relname, r.col, r.ct, r.col) INTO nxt USING nxt;
        END LOOP;
        EXECUTE format('SELECT %I::numeric FROM %I.%I WHERE %I IS NOT NULL ORDER BY %I LIMIT 1',
                       r.col, r.nspname, r.relname, r.col, r.col) INTO lowest;
        RAISE SQLSTATE 'LR901';   -- roll this block back, so its locks go now; the values read stay
      EXCEPTION WHEN SQLSTATE 'LR901' THEN
        max_value := top[1];
        read_at := clock_timestamp();
                WHEN lock_not_available THEN
        reason := format('%I.%I is locked', r.nspname, r.relname);
                WHEN out_of_memory THEN
        reason := 'the server''s lock table is full';
      END;
      -- 0.9.1: values spread like a hash, random or time-based number. A counter's highest values lie
      -- close together (gaps of 1, or a few where rows were deleted or inserts rolled back), or step
      -- evenly when it counts by more than one; and its rows fill a good part of the range between
      -- its lowest and highest value. Spread means all three gaps between the four highest distinct
      -- values exceed 10 and are not all equal, and the table holds under one row per thousand values
      -- of that range (or has never been counted, reltuples -1, as a partitioned parent is). One
      -- counter jump, such as an imported row far above the rest, leaves gaps of 1 below it and is
      -- still read as a counter.
      IF reason IS NULL AND cardinality(top) = 4 THEN
        gaps := ARRAY[top[1] - top[2], top[2] - top[3], top[3] - top[4]];
        IF gaps[1] > 10 AND gaps[2] > 10 AND gaps[3] > 10
           AND NOT (gaps[1] = gaps[2] AND gaps[2] = gaps[3])
           AND (r.est_rows < 0 OR r.est_rows < (top[1] - lowest + 1) / 1000) THEN
          not_counter := format('its values are spread like a hash, random or time-based number, not handed out one by one: '
                                'the four highest are %s apart, and %s rows span %s to %s',
                                array_to_string(gaps, ', '),
                                CASE WHEN r.est_rows < 0 THEN 'an uncounted number of' ELSE 'about ' || round(r.est_rows)::text END,
                                lowest, top[1]);
        END IF;
      END IF;
    END IF;
    RETURN NEXT;
  END LOOP;
END
$fn$;

COMMENT ON FUNCTION @extschema@.limit_runway_keys(boolean) IS
  'Integer primary-key and unique columns with no sequence: numbered by the application. For each, the '
  'btree index that leads with it, and, read through that index''s ends, the highest value and when it '
  'was read. reason says why a key was not read: no such index (the table is never scanned), no grant, '
  'or a lock. not_counter (0.9.1) says why a key is not a counter: a later column of a composite key, or '
  'values spread like a hash or random number; such a key is neither a finding nor sampled. The leading '
  'column of a composite key, such as a partitioned table''s (id, created_at), is read. Partitions '
  'are covered by their parent. Shared by limit_runway_findings(), limit_runway_sample() and '
  'limit_runway_unwatched().';

-- ---------------------------------------------------------------- relation file sizes, in batches (0.9.1)
-- pg_relation_size() for many relations at once: one statement for each batch, rolled back once its
-- sizes are in hand, so its locks go with it. One call per relation, each in a block of its own, was
-- 40,000 statements and subtransactions on a catalog of 20,000 never-analyzed tables with their TOAST
-- tables. A batch is at most a quarter of this call's lock budget (see limit_runway_keys()), 500 at
-- most. A batch that fails (a relation locked past lock_timeout, or dropped) is read one relation at a
-- time, and a relation that still cannot be read is left out. The answer maps oid to bytes.
CREATE FUNCTION @extschema@.limit_runway_relation_sizes(rels oid[])
RETURNS jsonb
LANGUAGE plpgsql STABLE
SET search_path = pg_catalog, pg_temp
-- 0.9.1: no JIT. Its catalog queries are estimated costly on a large catalog, and compiling them
-- took 0.6 s each on 20,000 tables, longer than running them.
SET jit = off
SET lock_timeout = '1s'
AS $fn$
DECLARE
  budget numeric := greatest(current_setting('max_locks_per_transaction')::numeric,
                             current_setting('max_locks_per_transaction')::numeric
                               * (current_setting('max_connections')::numeric
                                  + current_setting('max_prepared_transactions')::numeric) / 10);
  bsz    int := greatest(10, least(500, floor(budget / 4)))::int;
  n      int := coalesce(cardinality(rels), 0);
  i      int := 1;
  res    jsonb := '{}';
  part   jsonb;
  o      oid;
  sz     bigint;
BEGIN
  WHILE i <= n LOOP
    part := NULL;
    BEGIN
      SELECT jsonb_object_agg(x, pg_relation_size(x, 'main')) INTO part
        FROM unnest(rels[i:i + bsz - 1]) AS x WHERE x IS NOT NULL;
      RAISE SQLSTATE 'LR901';
    EXCEPTION WHEN SQLSTATE 'LR901' THEN res := res || coalesce(part, '{}');
              WHEN lock_not_available OR undefined_table OR insufficient_privilege THEN
      FOREACH o IN ARRAY rels[i:i + bsz - 1] LOOP
        sz := NULL;
        BEGIN
          sz := pg_relation_size(o, 'main');
          RAISE SQLSTATE 'LR901';
        EXCEPTION WHEN SQLSTATE 'LR901' THEN
                    IF sz IS NOT NULL THEN res := res || jsonb_build_object(o::text, sz); END IF;
                  WHEN lock_not_available OR undefined_table OR insufficient_privilege THEN NULL;
        END;
      END LOOP;
    END;
    i := i + bsz;
  END LOOP;
  RETURN res;
END
$fn$;

COMMENT ON FUNCTION @extschema@.limit_runway_relation_sizes(oid[]) IS
  'Internal (0.9.1): the main-fork file size of each relation given, as a jsonb object from oid to '
  'bytes, read in batches that each give their locks back at once. A relation that is gone or cannot '
  'be read is left out. Used by limit_runway_findings() and limit_runway_sample().';

-- ---------------------------------------------------------------- the minimum sampling span (0.9.0)
-- A rate fitted to two samples two seconds apart gave a date "tomorrow" in 0.8.0, and the alerts ranked
-- it under a day. No date is given now until the samples behind a rate cover limit_runway.min_span,
-- default 1 day; until then the finding goes by the share of the limit used, as one with no rate does.
-- Read in one place, so every path that gives a date (findings, the alerts, the commands' tiers,
-- limit_runway_rate()) applies the same rule. A value that is not an interval of zero or more falls back
-- to the default and says so, rather than failing the call (the rule limit_runway.peak_window follows).
CREATE FUNCTION @extschema@.limit_runway_min_span(OUT min_span interval, OUT bad_value text)
LANGUAGE plpgsql STABLE
SET search_path = pg_catalog, pg_temp
AS $fn$
BEGIN
  BEGIN
    min_span := coalesce(nullif(current_setting('limit_runway.min_span', true), '')::interval, interval '1 day');
    IF min_span < interval '0' THEN
      bad_value := current_setting('limit_runway.min_span', true); min_span := interval '1 day';
    END IF;
  EXCEPTION WHEN data_exception THEN
    bad_value := current_setting('limit_runway.min_span', true); min_span := interval '1 day';
  END;
END
$fn$;

COMMENT ON FUNCTION @extschema@.limit_runway_min_span() IS
  'The minimum time the samples behind a rate must cover before it gives a date: limit_runway.min_span, '
  'default 1 day. bad_value is the setting when it is not an interval of zero or more, and the default '
  'is used.';

-- ---------------------------------------------------------------- the rate, from the newest epoch
-- rate.md's rules, as one query per series: only the newest epoch; the slope over the last 7 days of it
-- beside the slope over the last 24 hours; the date from the NEWEST sample's position and limit. A
-- series with one sample has no rate, and one whose position has not moved has a rate of zero, which
-- the caller reports as "not moving", not as a date.
-- 0.9.0: each slope carries the time its two samples span, and gives a date only when that span reaches
-- limit_runway.min_span. The slopes themselves are still returned, so a reader can see the rate so far.
CREATE FUNCTION @extschema@.limit_runway_projection(p_kind text, p_object text)
RETURNS TABLE (
  samples          bigint,
  epoch            int,
  segment_start    timestamptz,
  newest_at        timestamptz,
  newest_position  numeric,
  newest_limit     numeric,
  rate_7d          numeric,
  rate_24h         numeric,
  until_7d         timestamptz,
  until_24h        timestamptz,
  average_gap      interval,
  -- 0.9.0, appended so every earlier column keeps its position.
  span_7d          interval,
  span_24h         interval,
  min_span         interval,
  min_span_bad     text,
  first_date_at    timestamptz
)
LANGUAGE sql STABLE
SET search_path = pg_catalog, pg_temp
AS $$
  WITH k AS (
    SELECT max(h.epoch) AS e FROM @extschema@.limit_runway_history h
     WHERE h.kind = p_kind AND h.object = p_object
  ), seg AS (
    SELECT h.sampled_at, h.position, h.limit_value FROM @extschema@.limit_runway_history h, k
     WHERE h.kind = p_kind AND h.object = p_object AND h.epoch = k.e
  ), n AS (
    SELECT * FROM seg ORDER BY sampled_at DESC LIMIT 1
  ), s AS (
    SELECT count(*) AS c, min(sampled_at) AS mn, max(sampled_at) AS mx FROM seg
  ), w7 AS (
    -- The window reaches 10% past its nominal length, so the sample that marks its start still counts
    -- when a scheduler's hourly tick lands a little after it: a series sampled hourly for 7 days has
    -- its 7-day point, rather than losing it to a second and falling back to a later one.
    SELECT seg.* FROM seg, n WHERE seg.sampled_at >= n.sampled_at - interval '7 days' * 1.1
                               AND seg.sampled_at < n.sampled_at
     ORDER BY seg.sampled_at LIMIT 1
  ), w24 AS (
    SELECT seg.* FROM seg, n WHERE seg.sampled_at >= n.sampled_at - interval '24 hours' * 1.1
                               AND seg.sampled_at < n.sampled_at
     ORDER BY seg.sampled_at LIMIT 1
  ), m AS (
    SELECT * FROM @extschema@.limit_runway_min_span()
  ), r AS (
    SELECT n.sampled_at AS at, n.position AS pos, n.limit_value AS lim,
           (n.position - w7.position)
             / nullif(extract(epoch FROM n.sampled_at - w7.sampled_at) / 86400, 0)   AS r7,
           (n.position - w24.position)
             / nullif(extract(epoch FROM n.sampled_at - w24.sampled_at) / 86400, 0)  AS r24,
           n.sampled_at - w7.sampled_at  AS sp7,
           n.sampled_at - w24.sampled_at AS sp24
      FROM n LEFT JOIN w7 ON true LEFT JOIN w24 ON true
  )
  SELECT s.c, k.e, s.mn, r.at, r.pos, r.lim, r.r7, r.r24,
         CASE WHEN r.r7  > 0 AND r.sp7  >= m.min_span
              THEN r.at + (greatest(r.lim - r.pos, 0) / r.r7)  * interval '1 day' END,
         CASE WHEN r.r24 > 0 AND r.sp24 >= m.min_span
              THEN r.at + (greatest(r.lim - r.pos, 0) / r.r24) * interval '1 day' END,
         CASE WHEN s.c > 1 THEN (s.mx - s.mn) / (s.c - 1) END,
         r.sp7, r.sp24, m.min_span, m.bad_value,
         -- When the 7-day slope can first give a date if sampling goes on: the oldest sample of the epoch
         -- plus the minimum span. NULL when the minimum is longer than the 7-day window can ever cover.
         CASE WHEN m.min_span <= interval '7 days' * 1.1 THEN s.mn + m.min_span END
    FROM r, s, k, m
$$;

COMMENT ON FUNCTION @extschema@.limit_runway_projection(text, text) IS
  'The rate of one series from limit_runway_history, within its newest epoch only: samples, the 7-day '
  'and 24-hour slopes per day, the time each slope spans, and the dates each gives from the newest '
  'sample. Since 0.9.0 a slope gives a date only when its span reaches limit_runway.min_span (default '
  '1 day); first_date_at is when the 7-day slope first can. No rows when the series has never been '
  'sampled.';

-- The projection as a finding: the state, the date that ranks it, the words appended to the detail, and
-- (0.9.0) the time span behind the date. One definition, used for every kind the sampler records, so a
-- sequence and an xid age are projected and worded by the same rules.
CREATE FUNCTION @extschema@.limit_runway_project(p_kind text, p_object text, p_verb text)
RETURNS TABLE (state text, until_date timestamptz, suffix text, rate_span interval)
LANGUAGE sql STABLE
SET search_path = pg_catalog, pg_temp
AS $$
  WITH p AS (SELECT * FROM @extschema@.limit_runway_projection(p_kind, p_object)),
  f AS (
    SELECT p.*,
           -- Too short: the 7-day slope does not span limit_runway.min_span yet, so no date and no
           -- "not moving" either; the finding goes by the share used until it does.
           (p.samples >= 2 AND (p.span_7d IS NULL OR p.span_7d < p.min_span)) AS short,
           -- rate.md: two slopes more than a factor of two apart are both given, not one chosen. Only a
           -- 24-hour slope that itself spans the minimum can disagree.
           (p.until_24h IS NOT NULL AND p.rate_7d > 0
            AND (p.rate_24h > 2 * p.rate_7d OR 2 * p.rate_24h < p.rate_7d)) AS disagree,
           rtrim(rtrim(round(p.rate_7d, 2)::text, '0'), '.')  AS r7t,
           rtrim(rtrim(round(p.rate_24h, 2)::text, '0'), '.') AS r24t,
           rtrim(rtrim(round((extract(epoch FROM p.newest_at - p.segment_start) / 86400)::numeric, 1)::text, '0'), '.')
             || CASE WHEN round((extract(epoch FROM p.newest_at - p.segment_start) / 86400)::numeric, 1) = 1
                     THEN ' day' ELSE ' days' END AS span
      FROM p
  ), g AS (
    SELECT f.*,
           CASE WHEN f.samples < 2 OR f.short OR coalesce(f.rate_7d, 0) <= 0 THEN NULL
                WHEN f.disagree AND f.until_24h < f.until_7d THEN f.until_24h
                ELSE f.until_7d END AS d,
           CASE WHEN f.samples < 2 OR f.short OR coalesce(f.rate_7d, 0) <= 0 THEN NULL
                WHEN f.disagree AND f.until_24h < f.until_7d THEN f.span_24h
                ELSE f.span_7d END AS d_span
      FROM f
  )
  SELECT CASE WHEN g.samples < 2 OR g.short THEN 'no rate yet'
              WHEN coalesce(g.rate_7d, 0) <= 0 THEN 'not moving'
              ELSE 'projected' END,
         g.d,
         CASE WHEN g.samples < 2
              THEN '; one sample so far, and a rate needs two'
              WHEN g.short
              THEN format('; %s samples over %s so far, and a date needs samples over at least %s (limit_runway.min_span)',
                          g.samples, date_trunc('second', g.newest_at - g.segment_start), g.min_span)
                   || CASE WHEN g.first_date_at IS NOT NULL
                           THEN format(': the first date from about %s, if sampling goes on',
                                       to_char(g.first_date_at, 'YYYY-MM-DD HH24:MI'))
                           ELSE ': that is longer than the 7-day window, so no date is ever given' END
              WHEN coalesce(g.rate_7d, 0) <= 0
              THEN format('; not moving: %s samples over %s show no change', g.samples, g.span)
              ELSE format('; at %s per day, from %s samples over %s, it %s about %s',
                          g.r7t, g.samples, g.span, p_verb, to_char(g.until_7d, 'YYYY-MM-DD HH24:MI'))
                   || CASE WHEN g.disagree
                           THEN format('; the last 24 hours ran at %s per day, which gives %s',
                                       g.r24t, to_char(g.until_24h, 'YYYY-MM-DD HH24:MI'))
                           ELSE '' END
         END
         || CASE WHEN g.epoch > 0
                 THEN format('; the rate is from samples since %s, when the series restarted',
                             to_char(g.segment_start, 'YYYY-MM-DD HH24:MI'))
                 ELSE '' END
         || CASE WHEN g.samples > 1 AND now() - g.newest_at > greatest(3 * g.average_gap, interval '1 hour')
                 THEN format('; the newest sample is %s old', date_trunc('minute', now() - g.newest_at))
                 ELSE '' END
         || CASE WHEN g.min_span_bad IS NOT NULL
                 THEN format('; limit_runway.min_span is %L, not an interval of zero or more: the default, 1 day, is used', g.min_span_bad)
                 ELSE '' END,
         g.d_span
    FROM g
$$;

COMMENT ON FUNCTION @extschema@.limit_runway_project(text, text, text) IS
  'One series'' projection as a finding: no rate yet, not moving, or projected with the date that ranks '
  'it, the words to append to its detail, and the time span behind that date. Both dates when the 7-day '
  'and 24-hour rates disagree by more than a factor of two, ranked by the sooner. Since 0.9.0, no date '
  'and no "not moving" until the samples span limit_runway.min_span.';


-- -------------------------------------------------------------------------------------------------
-- limit_runway_rate(): the projection with its two slopes and the reason it chose one.
-- -------------------------------------------------------------------------------------------------
-- limit_runway_findings() carries one date and a sentence. This exposes the raw pair: the 7-day and
-- 24-hour slopes, whether they disagree by more than a factor of two, and which one the projection
-- used. New function rather than columns on findings(), because a function's row type cannot be
-- extended without dropping and recreating it.
-- 0.9.0: the row type is unchanged, so a role granted it keeps the grant. A slope whose samples do not
-- span limit_runway.min_span gives no date: until_7d, until_24h and until_date are NULL for it, and
-- rate_source is 'too short' when neither slope spans it. rate_7d and rate_24h are still the raw slopes.
CREATE FUNCTION @extschema@.limit_runway_rate(p_kind text, p_object text)
RETURNS TABLE (
  kind              text,
  object            text,
  samples           bigint,
  epoch             int,
  segment_start     timestamptz,
  newest_at         timestamptz,
  newest_position   numeric,
  newest_limit      numeric,
  rate_7d           numeric,
  rate_24h          numeric,
  rate_source       text,
  disagree          boolean,
  until_7d          timestamptz,
  until_24h         timestamptz,
  until_date        timestamptz,
  average_gap       interval
)
LANGUAGE sql STABLE
SET search_path = pg_catalog, pg_temp
AS $$
  WITH p AS (
    SELECT * FROM @extschema@.limit_runway_projection(p_kind, p_object)
  ),
  c AS (
    -- The slopes that count: each only once its own samples span the minimum.
    SELECT p.*,
           CASE WHEN p.span_7d  >= p.min_span THEN p.rate_7d  END AS c7,
           CASE WHEN p.span_24h >= p.min_span THEN p.rate_24h END AS c24
      FROM p
  ),
  f AS (
    SELECT c.*,
           -- The same rule limit_runway_project() uses: more than a factor of two apart, and both
           -- slopes positive, means the reader gets both dates rather than one chosen silently.
           (c.c24 IS NOT NULL AND c.c7 > 0
            AND (c.c24 > 2 * c.c7 OR 2 * c.c24 < c.c7)) AS disagree
      FROM c
  )
  SELECT p_kind, p_object, f.samples, f.epoch, f.segment_start, f.newest_at,
         f.newest_position, f.newest_limit, f.rate_7d, f.rate_24h,
         CASE WHEN f.samples < 2 OR (f.rate_7d IS NULL AND f.rate_24h IS NULL) THEN 'none'
              WHEN f.c7 IS NULL AND f.c24 IS NULL THEN 'too short'
              WHEN f.c7 IS NULL THEN '24-hour'
              WHEN f.c24 IS NULL THEN '7-day'
              WHEN f.c7 <= 0 AND f.c24 <= 0 THEN 'flat'
              WHEN f.disagree THEN 'disagree'
              ELSE 'both' END,
         f.disagree,
         f.until_7d, f.until_24h,
         CASE WHEN f.disagree THEN least(f.until_7d, f.until_24h)
              ELSE coalesce(f.until_7d, f.until_24h) END,
         f.average_gap
    FROM f
$$;

COMMENT ON FUNCTION @extschema@.limit_runway_rate(text, text) IS
  'One series'' projection with both slopes: samples, epoch, segment start, newest observation, the '
  '7-day and 24-hour rates, rate_source (none, too short, 7-day, 24-hour, both, disagree or flat), a '
  'disagree flag using the factor-of-two rule, both projected dates and the date the finding would use. '
  'Since 0.9.0 a slope gives no date until its samples span limit_runway.min_span (default 1 day). No '
  'row when the series has never been sampled. Read-only.';

REVOKE EXECUTE ON FUNCTION @extschema@.limit_runway_rate(text, text) FROM PUBLIC;

-- ---------------------------------------------------------------- the time budget (0.10.0)
-- How long limit_runway_findings() and limit_runway_keys() may spend on their optional per-relation
-- reads (file sizes, behind-the-data reads, key reads, TOAST samples) before they leave the rest for a
-- later call. limit_runway.time_budget, an interval, default 20 s; a value that is not an interval of
-- zero or more falls back to the default and is returned in bad_value, rather than failing the call.
-- Where statement_timeout is set and two thirds of it is less, two thirds of it, so the answer comes
-- back before the timeout cancels it. The deadline counts from the start of the statement
-- (statement_timestamp()), the clock statement_timeout uses. On a busy server with 20,000 tables, slow
-- disks during checkpoints made 2 of 18 calls outrun a 30 s statement_timeout and lose every kind; past
-- the deadline a call now skips only those optional reads, and says so in one row per kind skipped.
CREATE FUNCTION @extschema@.limit_runway_time_budget(OUT budget interval, OUT deadline timestamptz, OUT bad_value text)
LANGUAGE plpgsql STABLE
SET search_path = pg_catalog, pg_temp
AS $fn$
DECLARE
  raw text := current_setting('limit_runway.time_budget', true);
  st  interval;
BEGIN
  budget := interval '20 seconds';
  IF raw IS NOT NULL AND btrim(raw) <> '' THEN
    BEGIN
      budget := raw::interval;
      IF budget < interval '0' THEN
        bad_value := raw; budget := interval '20 seconds';
      END IF;
    EXCEPTION WHEN data_exception THEN
      bad_value := raw; budget := interval '20 seconds';
    END;
  END IF;
  BEGIN
    st := current_setting('statement_timeout')::interval;
  EXCEPTION WHEN data_exception THEN
    st := interval '0';
  END;
  IF st > interval '0' AND st * 2 / 3 < budget THEN
    budget := st * 2 / 3;
  END IF;
  deadline := statement_timestamp() + budget;
END
$fn$;

COMMENT ON FUNCTION @extschema@.limit_runway_time_budget() IS
  'The time this statement''s optional per-relation reads may take (0.10.0): limit_runway.time_budget, '
  'default 20 s, or two thirds of statement_timeout where that is less; the deadline it gives, counted '
  'from the start of the statement; and bad_value, a setting that was not an interval of zero or more '
  '(the default is used). Read by limit_runway_findings() and limit_runway_keys(). Reads settings only.';

-- ---------------------------------------------------------------- the lock table (0.10.0)
-- The shared lock table holds every lock that is not a per-backend fast-path lock: any lock stronger
-- than ROW EXCLUSIVE, any lock past a backend's fast-path slots, advisory locks, transaction ids. It is
-- sized at server start for max_locks_per_transaction x (MaxBackends + max_prepared_transactions) locked
-- objects, and twice that many holders; MaxBackends is computed from settings, by the formula of each
-- major (InitializeMaxBackends):
--   14 to 16  max_connections + autovacuum_max_workers + 1 + max_worker_processes + max_wal_senders
--   17        max_connections + autovacuum_max_workers + max_worker_processes + max_wal_senders + 2
--   18, 19    max_connections + autovacuum_worker_slots + max_worker_processes + max_wal_senders + 2
-- Both hash tables may grow past that size into the server's spare shared memory, so a lock past it can
-- still succeed; once the spare memory is gone, any session that needs one more lock fails with "out of
-- shared memory", whatever it was doing. The entries count is the fuller of the two tables: locked objects,
-- or holders over two. Read from pg_locks, which any role may read and which takes no lock on a table:
-- it holds each lock partition's LWLock for the copy, which on a full table of about 15,000 entries
-- was measured at a few milliseconds (docs/rate.md). Predicate locks (SIReadLock) live in a table of
-- their own and are not counted.
CREATE FUNCTION @extschema@.limit_runway_lock_table(
  OUT capacity  numeric,
  OUT objects   numeric,
  OUT holders   numeric,
  OUT entries   numeric,
  OUT top_pid   int,
  OUT top_locks numeric)
LANGUAGE plpgsql STABLE
SET search_path = pg_catalog, pg_temp
AS $fn$
DECLARE
  v int := current_setting('server_version_num')::int;
BEGIN
  capacity := current_setting('max_locks_per_transaction')::numeric
            * (current_setting('max_connections')::numeric
               + CASE WHEN v >= 180000 THEN current_setting('autovacuum_worker_slots', true)::numeric
                      ELSE current_setting('autovacuum_max_workers')::numeric END
               + current_setting('max_worker_processes')::numeric
               + current_setting('max_wal_senders')::numeric
               + CASE WHEN v >= 170000 THEN 2 ELSE 1 END
               + current_setting('max_prepared_transactions')::numeric);
  WITH l AS MATERIALIZED (
    SELECT locktype, database, relation, page, tuple, virtualxid, transactionid, classid, objid, objsubid, pid
      FROM pg_locks WHERE NOT fastpath AND mode <> 'SIReadLock'
  )
  SELECT (SELECT count(*) FROM (SELECT DISTINCT locktype, database, relation, page, tuple, virtualxid,
                                                transactionid, classid, objid, objsubid FROM l) d),
         (SELECT count(*) FROM l),
         t.pid, t.n
    INTO objects, holders, top_pid, top_locks
    FROM (SELECT pid, count(*)::numeric AS n FROM l WHERE pid IS NOT NULL
           GROUP BY pid ORDER BY 2 DESC, 1 LIMIT 1) t
    RIGHT JOIN (SELECT 1) one ON true;
  entries := greatest(objects, ceil(holders / 2.0));
END
$fn$;

COMMENT ON FUNCTION @extschema@.limit_runway_lock_table() IS
  'The shared lock table now: its size from the settings (max_locks_per_transaction x (MaxBackends + '
  'max_prepared_transactions), MaxBackends by the formula of this major), the locked objects and holders '
  'in it (pg_locks rows that are not fast-path and not SIReadLock), entries (the fuller of objects '
  'and holders over two, since the holder table is twice the size), and the process holding the most. '
  'Reads pg_locks only, which any role may read; takes no table lock.';

-- ---------------------------------------------------------------- the NOTIFY queue (0.10.0)
-- NOTIFY messages wait in one queue for the whole server until every listening session has read past
-- them. It holds max_notify_queue_pages pages on 17 and later (default 1048576, 8 GB at 8 kB pages) and
-- 1048576 pages before 17, where the size is fixed. pg_notification_queue_usage() gives the share used,
-- needs no privilege and takes no table lock. Full, every transaction that has sent a NOTIFY fails at
-- COMMIT with "too many notifications in the NOTIFY queue".
CREATE FUNCTION @extschema@.limit_runway_notify_queue(OUT used numeric, OUT max_pages numeric, OUT pages numeric)
LANGUAGE sql STABLE
SET search_path = pg_catalog, pg_temp
AS $$
  SELECT u, m, round(u * m)
    FROM (SELECT pg_notification_queue_usage()::numeric AS u,
                 CASE WHEN current_setting('server_version_num')::int >= 170000
                      THEN current_setting('max_notify_queue_pages', true)::numeric
                      ELSE 1048576 END AS m) q
$$;

COMMENT ON FUNCTION @extschema@.limit_runway_notify_queue() IS
  'The server-wide NOTIFY queue now: the share used (pg_notification_queue_usage()), its size in pages '
  '(max_notify_queue_pages on 17 and later, 1048576 before) and the pages in use. No privilege needed; '
  'no table lock.';

-- ---------------------------------------------------------------- TOAST value IDs (0.10.0)
-- Every value a table stores out of line gets an ID that is unique within its TOAST table, an OID: about
-- 4 billion per TOAST table, whatever the table's size. New IDs come from the server-wide OID counter,
-- and an ID already in the TOAST table is skipped by looking it up in its index, so inserts slow down as
-- the table fills, and the server logs "still searching for an unused OID" past a million tries.
-- The number of values is estimated, never counted: a count reads the whole TOAST table. The chunk count
-- comes from the TOAST table's reltuples, which VACUUM keeps (ANALYZE of the parent does not touch it),
-- or, where it was never vacuumed, from its file size at four chunks a block, a rough figure (a block
-- holds four full chunks, and more when values end in short ones: 4.5 measured with values of two and
-- four chunks). A value is one chunk or more, so the chunk count is the most there can be. Reading the
-- TOAST table needs SELECT on it and USAGE on pg_toast: superuser or pg_read_all_data; measured on 14
-- to 19, the owner of the table is refused the pg_toast schema. Where this role can read the TOAST table and
-- p_sample is true, a sample of 100 blocks (ten runs of ten blocks spread evenly over the table, each
-- read by a TID range scan, so a call and the sampler read the same blocks; TABLESAMPLE is refused on a
-- TOAST table) gives the share of chunks that start a value (chunk_seq = 0), and the estimate is the
-- chunk count times that share. The sample takes ACCESS SHARE on the TOAST table under lock_timeout and
-- gives it back at once.
CREATE FUNCTION @extschema@.limit_runway_toast_values(p_table regclass, p_sample boolean DEFAULT true,
                                                       OUT chunks numeric, OUT est_values numeric, OUT how text)
LANGUAGE plpgsql STABLE
SET search_path = pg_catalog, pg_temp
SET lock_timeout = '1s'
AS $fn$
DECLARE
  t       oid;
  tup     real;
  pages   numeric;
  bs      numeric := current_setting('block_size')::numeric;
  first   numeric;
  seen    numeric;
  f1      numeric;
  s1      numeric;
BEGIN
  SELECT c.reltoastrelid, tc.reltuples, tc.relpages INTO t, tup, pages
    FROM pg_class c JOIN pg_class tc ON tc.oid = c.reltoastrelid WHERE c.oid = p_table;
  IF t IS NULL THEN RETURN; END IF;
  IF tup >= 0 THEN
    chunks := tup; how := 'chunks from reltuples';
  ELSE
    BEGIN
      pages := pg_relation_size(t, 'main') / bs;
      RAISE SQLSTATE 'LR901';
    EXCEPTION WHEN SQLSTATE 'LR901' THEN NULL;
              WHEN undefined_table OR insufficient_privilege OR lock_not_available THEN RETURN;
    END;
    chunks := pages * 4; how := 'chunks from the file size, four a block: never vacuumed';
  END IF;
  est_values := chunks;
  IF chunks = 0 THEN how := how || '; no value stored out of line'; RETURN; END IF;
  IF p_sample AND (has_table_privilege(t, 'SELECT') AND has_schema_privilege('pg_toast', 'USAGE')) THEN
    -- TABLESAMPLE is refused on a TOAST table, so the sample is ten runs of ten blocks, evenly spread,
    -- each read by a TID range scan (14 and later), never a full scan.
    BEGIN
      pages := coalesce(nullif(pages, 0), (pg_relation_size(t, 'main') / bs));
      first := 0; seen := 0;
      FOR i IN 0..9 LOOP
        EXECUTE format('SELECT count(*) FILTER (WHERE chunk_seq = 0), count(*) FROM %s WHERE ctid >= %L::tid AND ctid < %L::tid',
                       t::regclass, format('(%s,0)', floor(pages * i / 10)), format('(%s,0)', floor(pages * i / 10) + 10))
           INTO f1, s1;
        first := first + f1; seen := seen + s1;
      END LOOP;
      RAISE SQLSTATE 'LR901';
    EXCEPTION WHEN SQLSTATE 'LR901' THEN NULL;
              WHEN lock_not_available OR insufficient_privilege THEN first := NULL; seen := NULL;
    END;
    IF seen >= 20 THEN
      est_values := round(chunks * first / seen);
      how := how || format('; values estimated from a sample of %s chunks, %s of them the first of a value', seen, first);
      RETURN;
    END IF;
  END IF;
  how := how || '; values counted as one a chunk, the most there can be'
             || CASE WHEN p_sample AND NOT (has_table_privilege(t, 'SELECT') AND has_schema_privilege('pg_toast', 'USAGE')) THEN ': this role cannot read the TOAST table to sample it' ELSE '' END;
END
$fn$;

COMMENT ON FUNCTION @extschema@.limit_runway_toast_values(regclass, boolean) IS
  'An estimate of the values a table stores out of line, each holding one of its TOAST table''s about 4 '
  'billion value IDs: the chunk count (reltuples of the TOAST table, or its file size at four chunks a '
  'block where never vacuumed) times the share of chunks that start a value in a sample of about 100 '
  'blocks, where p_sample is true and this role can read the TOAST table; otherwise the chunk count, '
  'the most there can be. how says which. Never counts: a count reads the whole TOAST table.';

-- The order (docs/ranking.md): 1 failing now, 2 a date, 3 no rate yet or not moving (by share used),
-- 4 peaks, 5 not established. Class 2 holds fixed dates (a password's expiry, a partition's last bound)
-- and, since 0.2, projected ones, on one timeline.
CREATE FUNCTION @extschema@.limit_runway_findings(min_used numeric DEFAULT 0.5,
                                                  date_window interval DEFAULT interval '30 days')
RETURNS TABLE (
  rank_class     int,
  rank_label     text,
  kind           text,
  object         text,
  current_value  numeric,
  limit_value    numeric,
  used_fraction  numeric,
  until_date     timestamptz,
  state          text,
  detail         text,
  "then"         text[],
  unknowns       text[],
  -- 0.4: the last partition's LOWER bound, for a partition finding only. It pairs with until_date
  -- (that partition's upper bound) so the width, and the CREATE TABLE ... PARTITION OF that needs it,
  -- are exact. NULL for every other kind, and appended rather than inserted so every column that
  -- existed through 0.3.0 keeps its position. docs/act.md settled why it is carried here.
  from_date      timestamptz,
  -- 0.9.0, appended after from_date for the same reason. rate_span is the time the samples behind a
  -- projected date cover (NULL for a fixed date, or no date). observed_at is when current_value was
  -- read: now for a live read, the sample's time for a peak. read_via names how a value that needs a
  -- table read was read: 'index <name>' for a key without a sequence, 'file size' for a relation's size,
  -- and 'not read' where it could not be; NULL where the value comes from the catalogs or a view.
  rate_span      interval,
  observed_at    timestamptz,
  read_via       text
)
LANGUAGE plpgsql STABLE
-- 0.8.0: a pinned search_path, so no caller's schema can shadow an operator or function here.
SET search_path = pg_catalog, pg_temp
-- 0.9.1: no JIT. Its catalog queries are estimated costly on a large catalog, and compiling them
-- took 0.6 s each on 20,000 tables, longer than running them.
SET jit = off
-- A monitor never waits behind a lock: a probe that cannot get one in time becomes "not established".
SET lock_timeout = '1s'
AS $fn$
DECLARE
  r          record;
  colmax     numeric;
  eff        numeric;
  cur        numeric;
  data_at    numeric;
  frac       numeric;
  nv         numeric;
  step       numeric;
  nleft      numeric;
  total      numeric;
  wraps      boolean;
  taken      boolean;
  th         text[];
  un         text[];
  lbl        text[] := ARRAY['failing now', 'date', 'no rate yet', 'peak', 'not established'];
  reserved   int;
  nfiles     bigint;
  hasrows    boolean;
  lock_fp    numeric;
  lock_waits numeric;
  lock_wait_ms numeric;
  lock_reset timestamptz;
  unread     text[] := '{}';
  noseq      text[] := '{}';
  -- 0.9.1: behind-the-data reads, bounded per call by limit_runway.data_reads.
  d_idx      oid;
  d_cap      int;
  d_reads    int := 0;
  d_skip     int := 0;
  d_names    text[] := '{}';
  raw        text;
  szmap      jsonb;
  idxmap     jsonb;
  -- 0.2: rates, where the caller can read the samples. Without SELECT on the history every rate is
  -- unknown, and one row says so rather than every row quietly saying "no rate yet".
  can_hist   boolean := has_table_privilege('@extschema@.limit_runway_history', 'SELECT');
  sample_thr numeric := coalesce(nullif(current_setting('limit_runway.sample_min_used', true), '')::numeric, 0.10);
  pj         record;
  -- 0.8.0: the idle-slot date and the connection peak.
  idle_to    interval;
  idle_txt   text;
  idle_at    timestamptz;
  pk         numeric;
  pk_at      timestamptz;
  pk_now     boolean;
  pk_obj     text;
  peak_win   interval := interval '7 days';
  peak_bad   text;
  -- 0.9.0: the three appended columns, set through these and cleared at every RETURN NEXT, so a value
  -- never carries from one row to the next.
  rspan      interval;
  obs        timestamptz;
  via        text;
  kr         record;
  bs         numeric := current_setting('block_size')::numeric;
  relmax     numeric;
  -- 0.9.1: keys left for a later call by limit_runway.key_reads, reported as one row.
  k_skip     int := 0;
  k_names    text[] := '{}';
  k_why      text;
  -- 0.10.0: the lock table, the NOTIFY queue and one TOAST estimate.
  lt         record;
  nq         record;
  tv         record;
  hr         record;
  nh         int;
  -- 0.10.0: the time budget, and what was left unread when it ran out.
  tb         record;
  rels       oid[];
  ri         int;
  s_skip     int := 0;
  d_time     boolean := false;
  tv_skip    int := 0;
  tv_names   text[] := '{}';
BEGIN
  SELECT * INTO tb FROM @extschema@.limit_runway_time_budget();
  -- limit_runway.peak_window is read once. A value that is not a positive interval does not fail the
  -- whole call: the default is used and every connection row says so (audit LR-4).
  BEGIN
    peak_win := coalesce(nullif(current_setting('limit_runway.peak_window', true), '')::interval, interval '7 days');
    IF peak_win <= interval '0' THEN
      peak_bad := current_setting('limit_runway.peak_window', true); peak_win := interval '7 days';
    END IF;
  EXCEPTION WHEN data_exception THEN
    peak_bad := current_setting('limit_runway.peak_window', true); peak_win := interval '7 days';
  END;
  -- ---------------------------------------------------------------- sequences tied to a column
  -- s1 to s3, s11, s12. The limit is the tighter of the sequence's own and the COLUMN's type, found
  -- through pg_depend (s1: a bigint sequence on an int4 column). A failed insert still consumes a value
  -- (s1), so a sequence can stand past the column's maximum: that is "exhausted", never a negative count.
  -- A sequence behind its data (s12) collides on the next default id: a state with a fix to run by hand,
  -- detected only through an index whose leading column is the column, never a scan.
  -- 0.9.1: one statement per sequence whose table is not empty, and at most limit_runway.data_reads
  -- (default 5000) of them per call. A table whose file is 0 bytes has no key the sequence could
  -- collide with, and costs no read: a busy catalog of 20,000 empty serial tables took 6 s of reads
  -- with no load, 9 s with pgbench running. A table that has been analyzed is read whatever its size.
  -- Sequences past the cap are one not-established row, as keys past limit_runway.key_reads are.
  raw := current_setting('limit_runway.data_reads', true);
  d_cap := CASE WHEN raw ~ '^\s*[0-9]{1,9}\s*$' AND raw::int > 0 THEN raw::int ELSE 5000 END;
  -- The file sizes the relation-size check below needs, read here once, in batches: a table found
  -- empty here (0 bytes) needs no behind-the-data read either. A relation that has never been
  -- vacuumed or analyzed is read whatever its relpages say, except a TOAST table whose table is empty:
  -- with no rows, nothing points into it (a TRUNCATE empties both, and a VACUUM that shrinks the table
  -- also counts the TOAST table). On 20,000 never-analyzed tables that is half the reads.
  -- 0.10.0: 500 relations at a time, and none once the time budget is spent: those left are one
  -- not-established row under relation size, and a table with no size here is read for its data as if
  -- it were not empty.
  szmap := '{}';
  rels := ARRAY(SELECT c.oid FROM pg_class c
                 WHERE c.relkind IN ('r', 'm', 'i') AND c.relpersistence <> 't'
                   AND (c.relpages::numeric >= 4294967295::numeric / 100 OR c.reltuples < 0));
  ri := 1;
  WHILE ri <= coalesce(cardinality(rels), 0) LOOP
    IF clock_timestamp() >= tb.deadline THEN s_skip := s_skip + cardinality(rels) - ri + 1; EXIT; END IF;
    szmap := szmap || @extschema@.limit_runway_relation_sizes(rels[ri:ri + 499]);
    ri := ri + 500;
  END LOOP;
  rels := ARRAY(SELECT c.oid FROM pg_class c JOIN pg_class o ON o.reltoastrelid = c.oid
                 WHERE c.relkind = 't' AND c.relpersistence <> 't'
                   AND (c.relpages::numeric >= 4294967295::numeric / 100 OR c.reltuples < 0)
                   AND coalesce((szmap ->> o.oid::text)::numeric, 1) > 0);
  ri := 1;
  WHILE ri <= coalesce(cardinality(rels), 0) LOOP
    IF clock_timestamp() >= tb.deadline THEN s_skip := s_skip + cardinality(rels) - ri + 1; EXIT; END IF;
    szmap := szmap || @extschema@.limit_runway_relation_sizes(rels[ri:ri + 499]);
    ri := ri + 500;
  END LOOP;
  -- The index each owned sequence's column would be read through, in one catalog query, rather than
  -- a query per sequence.
  SELECT coalesce(jsonb_object_agg(d.refobjid::text || ':' || d.refobjsubid, ix.oid), '{}') INTO idxmap
    FROM pg_depend d
    JOIN pg_class sq ON sq.oid = d.objid AND sq.relkind = 'S'
    CROSS JOIN LATERAL (
      SELECT ic.oid FROM pg_index i JOIN pg_class ic ON ic.oid = i.indexrelid JOIN pg_am am ON am.oid = ic.relam
       WHERE i.indrelid = d.refobjid AND i.indkey[0] = d.refobjsubid AND am.amname = 'btree'
         AND i.indpred IS NULL AND i.indisvalid
       ORDER BY i.indisunique DESC, ic.oid LIMIT 1) ix
   WHERE d.classid = 'pg_class'::regclass AND d.refclassid = 'pg_class'::regclass
     AND d.deptype IN ('a', 'i') AND d.refobjsubid > 0;
  FOR r IN SELECT * FROM @extschema@.limit_runway_sequences()
  LOOP
    th := '{}'; un := '{}';
    kind := 'sequence';
    object := r.object;
    colmax := r.colmax;
    IF NOT r.readable THEN
      noseq := noseq || format('%I.%I', r.seq_schema, r.seq_name);   -- reported once below
      CONTINUE;
    END IF;
    IF r.locked THEN
      noseq := noseq || format('%I.%I (locked)', r.seq_schema, r.seq_name);
      CONTINUE;
    END IF;
    -- Counted in calls of nextval() by limit_runway_sequences(), the one place that arithmetic lives,
    -- so the sampler and this function cannot disagree about what "calls left" means.
    nv := r.nv; cur := r.cur; step := r.step; eff := r.eff; nleft := r.nleft; total := r.total;
    wraps := r.wraps; frac := r.frac;
    IF eff < coalesce(colmax, eff) AND r.inc > 0 AND NOT r.seqcycle THEN
      th := th || format('the limit is the sequence''s MAXVALUE %s, not the column''s %s', eff, r.coltype);
    END IF;

    -- The data: only through an index whose leading column is this one (s12, s13), at the end the
    -- sequence is heading for: the highest key for an ascending sequence, the lowest for a descending one.
    data_at := NULL; taken := NULL;
    IF r.attname IS NOT NULL THEN
      d_idx := (idxmap ->> (r.tbl_oid::text || ':' || r.attnum))::oid;
      IF d_idx IS NOT NULL THEN
        IF NOT (has_table_privilege(r.tbl_oid, 'SELECT') AND has_schema_privilege(r.tbl_schema, 'USAGE')) THEN
          un := un || format('whether the sequence is behind the data is not established: this role cannot read %I.%I', r.tbl_schema, r.tbl_name);
          unread := unread || object;
        ELSIF d_reads >= d_cap OR d_time OR clock_timestamp() >= tb.deadline THEN
          IF d_reads < d_cap THEN d_time := true; END IF;   -- 0.10.0: the time budget ran out first
          d_skip := d_skip + 1;
          IF d_skip <= 5 THEN d_names := d_names || object; END IF;
          un := un || CASE WHEN d_time
                        THEN format('whether the sequence is behind the data is not established: not read in this call, limit_runway.time_budget (%s) was reached', tb.budget)
                        ELSE format('whether the sequence is behind the data is not established: not read in this call, limit_runway.data_reads is %s', d_cap) END;
        ELSE
          -- The index's end entry: ORDER BY ... LIMIT 1 reads one leaf page, however large the table, and
          -- whether the next value is already taken is one more index lookup. 0.9.1: both in one statement,
          -- so one plan per sequence instead of two; on 20,000 serial tables that is 20,000 plans fewer.
          BEGIN
            IF coalesce((szmap ->> r.tbl_oid::text)::numeric, 1) > 0 THEN
              d_reads := d_reads + 1;
              EXECUTE format('SELECT (SELECT %I::numeric FROM %I.%I WHERE %I IS NOT NULL ORDER BY %I %s LIMIT 1), '
                             'EXISTS (SELECT 1 FROM %I.%I WHERE %I = $1)',
                             r.attname, r.tbl_schema, r.tbl_name, r.attname, r.attname,
                             CASE WHEN r.inc > 0 THEN 'DESC' ELSE 'ASC' END,
                             r.tbl_schema, r.tbl_name, r.attname) INTO data_at, taken USING nv;
            ELSE
              taken := false;   -- the table is 0 bytes: no row, so nothing the sequence could collide with
            END IF;
            RAISE SQLSTATE 'LR901';   -- 0.9.1: roll this block back, so its locks go now; the values read stay
          EXCEPTION WHEN SQLSTATE 'LR901' THEN NULL;
                    WHEN lock_not_available THEN
            un := un || format('whether the sequence is behind the data is not established: %I.%I is locked', r.tbl_schema, r.tbl_name);
                    WHEN undefined_table THEN NULL;   -- the index dropped since the catalog read
          END;
        END IF;
      ELSE
        un := un || format('whether the sequence is behind the data is not established: no btree index leads with %I, and the table is not scanned', r.attname);
      END IF;
    END IF;

    -- A column DEFAULT nextval() is not a dependency, so a sequence wired that way has no column for
    -- this extension to read, and eff below is the sequence's own MAXVALUE rather than the column's.
    -- Said as an unknown rather than left as a number that reads like an answer, because the column's
    -- limit is the real one and it is lower: an int4 column next to a bigint sequence runs out at
    -- 2147483647, and the sequence's own ceiling is far above that. Found by testing the shape, after
    -- documenting the standalone case and nearly concluding there was no gap (docs/rate.md).
    IF r.dflt_object IS NOT NULL AND r.coltype IS NULL THEN
      un := un || format('the limit shown is the sequence''s own MAXVALUE, not %s''s: that column calls nextval() on this sequence by DEFAULT, and a DEFAULT is not a dependency, so the column limit cannot be read. ALTER SEQUENCE %I.%I OWNED BY %s; makes it visible',
                         r.dflt_coltype, r.seq_schema, r.seq_name, r.dflt_object);
    END IF;

    current_value := cur; limit_value := eff; until_date := NULL; from_date := NULL; "then" := th; unknowns := un;
    -- The four states, each on its own test: behind the data, exhausted, a count, nothing to report.
    IF data_at IS NOT NULL AND ((r.inc > 0 AND data_at >= nv) OR (r.inc < 0 AND data_at <= nv)) THEN
      -- Keys already exist where the sequence is heading. For a cycling sequence that is the wrap.
      rank_class := 1; used_fraction := NULL;
      state := CASE WHEN r.seqcycle THEN 'cycled into existing keys' ELSE 'behind the data' END;
      -- setval past the data is the fix only for a sequence that does not cycle: a cycling one set to the
      -- end of its data wraps straight back into it (s3_cyc, s13_ring).
      detail := format('%s (sequence at %s, data at %s): %s. %s',
                       CASE WHEN r.seqcycle THEN 'the sequence has wrapped into existing keys' ELSE 'the sequence is behind the data' END,
                       cur, data_at,
                       CASE WHEN taken THEN format('the next default id, %s, is already taken, so the next insert fails', nv)
                            ELSE format('default ids from %s to %s collide with any rows that hold them', nv, data_at) END,
                       CASE WHEN r.seqcycle
                            THEN 'No setval fixes a cycling sequence: it would wrap back into the same keys. Free the old keys, or widen its range'
                            ELSE format('Fix, to run by hand: SELECT setval(%L, %s)', format('%I.%I', r.seq_schema, r.seq_name), data_at) END);
      rank_label := lbl[rank_class]; rate_span := rspan; observed_at := coalesce(obs, now()); read_via := via; rspan := NULL; obs := NULL; via := NULL; RETURN NEXT;
    ELSIF nleft = 0 AND NOT wraps THEN
      -- No call left: the next nextval() fails, or hands out a value the column cannot hold (s1).
      rank_class := 1; used_fraction := NULL; state := 'exhausted';
      detail := format('%s (%s) is exhausted: the limit is %s%s', object, coalesce(r.coltype, 'sequence'), eff,
                       CASE
                         -- Past the limit, which only burned values can do: nextval consumed them, so the
                         -- position is beyond eff and there is nothing left to hand out.
                         WHEN (r.inc > 0 AND cur > eff) OR (r.inc < 0 AND cur < eff)
                           THEN format(', and the sequence stands past it at %s: failed inserts still consume values', cur)
                         -- At the limit, and the limit IS the sequence's own ceiling, so there is no next
                         -- value at all: nextval() raises "reached maximum value" rather than returning one.
                         -- Saying "the next value would be %s" names a number the server has already
                         -- refused to produce, and an operator watching a pager sees the message and then
                         -- sees the error, which is two pieces of software disagreeing (s14).
                         WHEN eff = CASE WHEN r.inc > 0 THEN r.seqmax ELSE r.seqmin END
                           THEN CASE WHEN r.inc > 0
                                     THEN format(', and the next call fails: %s is the sequence''s MAXVALUE', eff)
                                     ELSE format(', and the next call fails: %s is the sequence''s MINVALUE', eff) END
                         -- At a limit narrower than the sequence, set by the column: the sequence does still
                         -- have a next value, and it is the column that will reject it.
                         ELSE format(', and the next value %s is past what %s can hold', nv, coalesce(r.coltype, 'the column'))
                       END);
      rank_label := lbl[rank_class]; rate_span := rspan; observed_at := coalesce(obs, now()); read_via := via; rspan := NULL; obs := NULL; via := NULL; RETURN NEXT;
    ELSIF frac >= min_used
          OR (can_hist AND frac >= sample_thr
              AND EXISTS (SELECT 1 FROM @extschema@.limit_runway_project('sequence', object,
                                          CASE WHEN wraps THEN 'wraps' ELSE 'runs out' END) p
                           WHERE p.until_date <= now() + date_window)) THEN
      rank_class := 3; used_fraction := round(frac, 4); state := 'no rate yet';
      -- nleft and total are counts of calls, never negative, and nleft <= total, so frac is in 0..1.
      detail := format('%s of %s values left%s (%s, %s%s)', nleft, total,
                       CASE WHEN wraps THEN format(' before it wraps to %s', CASE WHEN r.inc > 0 THEN r.seqmin ELSE r.seqmax END) ELSE '' END,
                       coalesce(r.coltype, 'sequence'), CASE WHEN r.inc > 0 THEN 'ascending' ELSE 'descending' END,
                       CASE WHEN step <> 1 THEN format(' by %s', step) ELSE '' END);
      IF wraps THEN
        "then" := "then" || 'it cycles instead of failing: after the wrap, inserts collide with any keys still held from the last pass'::text;
      END IF;
      IF can_hist THEN
        SELECT * INTO pj FROM @extschema@.limit_runway_project('sequence', object,
                                CASE WHEN wraps THEN 'wraps' ELSE 'runs out' END);
        IF FOUND THEN
          state := pj.state; until_date := pj.until_date; rspan := pj.rate_span; detail := detail || pj.suffix;
          IF pj.until_date IS NOT NULL THEN
            rank_class := 2;
            "then" := "then" || 'the rate counts calls of nextval(), failed inserts included, so the real date can come sooner: an error band this tool cannot narrow'::text;
          END IF;
        END IF;
      END IF;
      rank_label := lbl[rank_class]; rate_span := rspan; observed_at := coalesce(obs, now()); read_via := via; rspan := NULL; obs := NULL; via := NULL; RETURN NEXT;
    ELSIF r.attname IS NOT NULL AND NOT has_table_privilege(r.tbl_oid, 'SELECT') THEN
      NULL;   -- counted in unread, reported once below
    ELSIF cardinality(un) > 0 THEN
      -- Far from its limit, but whether it is behind its data could not be read: a gap, listed.
      rank_class := 5; used_fraction := NULL; state := 'not established';
      detail := un[1]; unknowns := un;
      rank_label := lbl[rank_class]; rate_span := rspan; observed_at := coalesce(obs, now()); read_via := via; rspan := NULL; obs := NULL; via := NULL; RETURN NEXT;
    END IF;
  END LOOP;
  IF d_skip > 0 THEN
    kind := 'sequence'; object := 'sequences not read against their data';
    rank_class := 5; state := 'not established'; current_value := NULL; limit_value := NULL;
    used_fraction := NULL; until_date := NULL; from_date := NULL; "then" := '{}';
    detail := format('not checked: whether %s sequence(s) are behind their data was not read in this call (%s; their own limits are reported as usual), among them %s',
                     d_skip,
                     CASE WHEN d_time THEN format('limit_runway.time_budget (%s) was reached%s', tb.budget,
                                                  CASE WHEN tb.bad_value IS NOT NULL THEN format(', the default, as %L is not an interval of zero or more', tb.bad_value) ELSE '' END)
                          ELSE format('limit_runway.data_reads is %s', d_cap) END,
                     array_to_string(d_names, ', '));
    unknowns := ARRAY[detail]; via := 'not read';
    rank_label := lbl[rank_class]; rate_span := rspan; observed_at := now(); read_via := via; rspan := NULL; obs := NULL; via := NULL; RETURN NEXT;
  END IF;
  -- One row for all the sequences, and one for all the columns, the role cannot read, rather than one
  -- each: each is one gap, in the grants.
  IF cardinality(noseq) > 0 THEN
    kind := 'sequence'; object := format('%s sequence(s) this role cannot read', cardinality(noseq));
    rank_class := 5; state := 'not established'; current_value := NULL; limit_value := NULL;
    used_fraction := NULL; until_date := NULL; from_date := NULL; "then" := '{}';
    detail := format('how close they are to their limits is not established: %s%s',
                     array_to_string(noseq[1:5], ', '), CASE WHEN cardinality(noseq) > 5 THEN ', ...' ELSE '' END);
    unknowns := ARRAY[detail];
    rank_label := lbl[rank_class]; rate_span := rspan; observed_at := coalesce(obs, now()); read_via := via; rspan := NULL; obs := NULL; via := NULL; RETURN NEXT;
  END IF;
  IF cardinality(unread) > 0 THEN
    kind := 'sequence'; object := format('%s column(s) this role cannot read', cardinality(unread));
    rank_class := 5; state := 'not established'; current_value := NULL; limit_value := NULL;
    used_fraction := NULL; until_date := NULL; from_date := NULL; "then" := '{}';
    detail := format('whether their sequences are behind the data is not established: %s%s',
                     array_to_string(unread[1:5], ', '), CASE WHEN cardinality(unread) > 5 THEN ', ...' ELSE '' END);
    unknowns := ARRAY[detail];
    rank_label := lbl[rank_class]; rate_span := rspan; observed_at := coalesce(obs, now()); read_via := via; rspan := NULL; obs := NULL; via := NULL; RETURN NEXT;
  END IF;

  -- ---------------------------------------------------------------- foreign keys narrower than the parent
  -- s4: the parent's sequence feeds a wider key; the child column runs out first.
  FOR r IN
    SELECT con.conname, cn.nspname AS child_schema, c.relname AS child_tbl, ca.attname AS child_col,
           ca.atttypid AS child_type, format_type(ca.atttypid, ca.atttypmod) AS child_coltype,
           pn.nspname AS par_schema, p.relname AS par_tbl, pa.attname AS par_col,
           format_type(pa.atttypid, pa.atttypmod) AS par_coltype, ps.last_value,
           has_sequence_privilege(s.oid, 'SELECT') AS can_read_seq, s.relname AS seq_name,
           (SELECT nspname FROM pg_namespace WHERE oid = s.relnamespace) AS seq_schema
      FROM pg_constraint con
      JOIN pg_class c ON c.oid = con.conrelid JOIN pg_namespace cn ON cn.oid = c.relnamespace
      JOIN pg_class p ON p.oid = con.confrelid JOIN pg_namespace pn ON pn.oid = p.relnamespace
      -- One row per column pair. A composite foreign key is read pair by pair, so the int4 child
      -- column against a bigint parent column is found rather than skipped. conkey[1] alone missed
      -- every composite key in silence (0.5.2).
      JOIN LATERAL unnest(con.conkey, con.confkey) AS k(child_attnum, parent_attnum) ON true
      JOIN pg_attribute ca ON ca.attrelid = con.conrelid AND ca.attnum = k.child_attnum
      JOIN pg_attribute pa ON pa.attrelid = con.confrelid AND pa.attnum = k.parent_attnum
      JOIN pg_depend d ON d.refobjid = p.oid AND d.refobjsubid = pa.attnum AND d.deptype IN ('a', 'i')
                      AND d.classid = 'pg_class'::regclass
      JOIN pg_class s ON s.oid = d.objid AND s.relkind = 'S'
      JOIN pg_sequences ps ON ps.schemaname = (SELECT nspname FROM pg_namespace WHERE oid = s.relnamespace)
                          AND ps.sequencename = s.relname
     WHERE con.contype = 'f'
       AND ca.atttypid IN ('int2'::regtype, 'int4'::regtype)
       AND pa.atttypid IN ('int4'::regtype, 'int8'::regtype) AND ca.atttypid <> pa.atttypid
  LOOP
    -- 0.2: a parent sequence this role cannot read was a position of 0 here, which is "fine". It is
    -- not established, and is listed with the other sequences the role cannot read.
    IF NOT r.can_read_seq THEN
      noseq := noseq || format('%I.%I', r.seq_schema, r.seq_name);
      CONTINUE;
    END IF;
    colmax := CASE r.child_type WHEN 'int2'::regtype THEN 32767 ELSE 2147483647 END;
    kind := 'foreign key'; object := format('%I.%I.%I', r.child_schema, r.child_tbl, r.child_col);
    current_value := coalesce(r.last_value, 0); limit_value := colmax; until_date := NULL; from_date := NULL; unknowns := '{}';
    "then" := ARRAY[format('the limit is reached through the parent: %I.%I.%I is %s', r.par_schema, r.par_tbl, r.par_col, r.par_coltype)];
    IF coalesce(r.last_value, 0) > colmax THEN
      rank_class := 1; used_fraction := NULL; state := 'exhausted';
      detail := format('%s (%s) can no longer reference new rows of %I.%I: the parent key is at %s, past %s',
                       object, r.child_coltype, r.par_schema, r.par_tbl, r.last_value, colmax);
      rank_label := lbl[rank_class]; rate_span := rspan; observed_at := coalesce(obs, now()); read_via := via; rspan := NULL; obs := NULL; via := NULL; RETURN NEXT;
    ELSIF coalesce(r.last_value, 0) / colmax >= min_used THEN
      rank_class := 3; used_fraction := round(coalesce(r.last_value, 0) / colmax, 4); state := 'no rate yet';
      detail := format('%s of %s values left before %s (%s) cannot reference the parent', colmax - r.last_value, colmax, object, r.child_coltype);
      IF can_hist THEN
        SELECT * INTO pj FROM @extschema@.limit_runway_project('foreign key', object, 'runs out');
        IF FOUND THEN
          state := pj.state; until_date := pj.until_date; rspan := pj.rate_span; detail := detail || pj.suffix;
          IF pj.until_date IS NOT NULL THEN rank_class := 2; END IF;
        END IF;
      END IF;
      rank_label := lbl[rank_class]; rate_span := rspan; observed_at := coalesce(obs, now()); read_via := via; rspan := NULL; obs := NULL; via := NULL; RETURN NEXT;
    END IF;
  END LOOP;

  -- ---------------------------------------------------------------- keys without a sequence (0.9.0)
  -- The highest value of a key the application numbers, read through the end of the btree index that
  -- leads with it (limit_runway_keys()), against its type's maximum. Reported by the sequence rule:
  -- from min_used, or from the sampling threshold when a date falls inside the window. A key that could
  -- not be read is never skipped: it gets its own not-established row naming why, one per key, so a
  -- reader can tell "not checked" from "fine". A key that is no counter (0.9.1: part of a composite
  -- key, or values spread like a hash) is not a finding; limit_runway_unwatched() names it and why.
  -- 0.9.1: keys() releases each key's locks once it is read and reads at most limit_runway.key_reads
  -- keys, riskiest first. Those left over are one not-established row, not one row each, so a server
  -- with 20,000 tables gets one line saying how many were not read and how to read more. Should keys()
  -- still fail (the lock table full because of other sessions), that is one row too, and every other
  -- kind is still reported.
  BEGIN
  FOR kr IN SELECT * FROM @extschema@.limit_runway_keys(true) WHERE not_counter IS NULL
  LOOP
    kind := 'key'; object := kr.object; from_date := NULL; until_date := NULL; unknowns := '{}';
    IF kr.reason LIKE 'not read in this call:%' THEN
      k_skip := k_skip + 1;
      IF k_skip <= 5 THEN k_names := k_names || kr.object; END IF;
      k_why := kr.reason;
      CONTINUE;
    END IF;
    IF kr.reason IS NOT NULL THEN
      rank_class := 5; state := 'not established';
      current_value := NULL; limit_value := kr.typmax; used_fraction := NULL; "then" := '{}';
      detail := format('not checked: %s (%s %s, numbered by the application)', kr.reason, kr.coltype, kr.key_kind);
      unknowns := ARRAY[detail];
      via := 'not read';
      rank_label := lbl[rank_class]; rate_span := rspan; observed_at := coalesce(obs, now()); read_via := via; rspan := NULL; obs := NULL; via := NULL; RETURN NEXT;
      CONTINUE;
    END IF;
    cur := coalesce(kr.max_value, 0);
    frac := greatest(cur, 0) / kr.typmax;
    current_value := cur; limit_value := kr.typmax;
    "then" := ARRAY['the application numbers this key, so its own scheme decides the next value: the count assumes keys keep rising from the highest one'];
    obs := kr.read_at; via := format('index %s', kr.index_name);
    IF cur >= kr.typmax THEN
      rank_class := 1; used_fraction := NULL; state := 'exhausted';
      detail := format('%s (%s %s, numbered by the application) is at its type''s maximum %s: the next higher key cannot be stored',
                       object, kr.coltype, kr.key_kind, kr.typmax);
      rank_label := lbl[rank_class]; rate_span := rspan; observed_at := coalesce(obs, now()); read_via := via; rspan := NULL; obs := NULL; via := NULL; RETURN NEXT;
    ELSIF frac >= min_used
          OR (can_hist AND frac >= sample_thr
              AND EXISTS (SELECT 1 FROM @extschema@.limit_runway_project('key', object, 'runs out') p
                           WHERE p.until_date <= now() + date_window)) THEN
      rank_class := 3; used_fraction := round(frac, 4); state := 'no rate yet';
      detail := format('%s of %s values left above the highest key, %s (%s %s, numbered by the application)',
                       kr.typmax - cur, kr.typmax, cur, kr.coltype, kr.key_kind);
      IF can_hist THEN
        SELECT * INTO pj FROM @extschema@.limit_runway_project('key', object, 'runs out');
        IF FOUND THEN
          state := pj.state; until_date := pj.until_date; rspan := pj.rate_span; detail := detail || pj.suffix;
          IF pj.until_date IS NOT NULL THEN rank_class := 2; END IF;
        END IF;
      END IF;
      rank_label := lbl[rank_class]; rate_span := rspan; observed_at := coalesce(obs, now()); read_via := via; rspan := NULL; obs := NULL; via := NULL; RETURN NEXT;
    ELSE
      obs := NULL; via := NULL;
    END IF;
  END LOOP;
  EXCEPTION WHEN out_of_memory OR lock_not_available THEN
    k_skip := -1; k_why := SQLERRM;
  END;
  IF k_skip <> 0 THEN
    kind := 'key'; object := 'keys not read'; rank_class := 5; state := 'not established';
    current_value := NULL; limit_value := NULL; used_fraction := NULL; from_date := NULL; until_date := NULL; "then" := '{}';
    detail := CASE WHEN k_skip > 0
                THEN format('not checked: %s keys numbered by the application were not read (%s), among them %s',
                            k_skip, k_why, array_to_string(k_names, ', '))
                ELSE format('not checked: the keys numbered by the application could not be read: %s', k_why) END;
    unknowns := ARRAY[detail]; via := 'not read';
    rank_label := lbl[rank_class]; rate_span := rspan; observed_at := now(); read_via := via; rspan := NULL; obs := NULL; via := NULL; RETURN NEXT;
  END IF;

  -- ---------------------------------------------------------------- transaction IDs and MultiXacts
  -- s5: read without assigning an xid. A forced vacuum need not lower the age, so the finding says so
  -- rather than promising the vacuum fixes it. Tables are listed only once past their own effective
  -- autovacuum_freeze_max_age; the database once past the server's.
  FOR r IN
    SELECT datname, age(datfrozenxid)::numeric AS xa, mxid_age(datminmxid)::numeric AS ma FROM pg_database WHERE datallowconn
  LOOP
    IF r.xa >= current_setting('autovacuum_freeze_max_age')::numeric THEN
      kind := 'xid'; object := format('database %I', r.datname); rank_class := 3;
      current_value := r.xa; limit_value := 2147483648; used_fraction := round(r.xa / 2147483648, 4);
      until_date := NULL; from_date := NULL; state := 'no rate yet'; unknowns := '{}';
      detail := format('xid age %s: past autovacuum_freeze_max_age %s; failsafe at %s; wraparound at 2147483648',
                       r.xa, current_setting('autovacuum_freeze_max_age'), current_setting('vacuum_failsafe_age'));
      "then" := ARRAY['a forced vacuum need not lower the age: it freezes only rows older than vacuum_freeze_min_age'];
      IF can_hist THEN
        SELECT * INTO pj FROM @extschema@.limit_runway_project('xid', object, 'reaches wraparound');
        IF FOUND THEN
          state := pj.state; until_date := pj.until_date; rspan := pj.rate_span; detail := detail || pj.suffix;
          IF pj.until_date IS NOT NULL THEN rank_class := 2; END IF;
        END IF;
      END IF;
      rank_label := lbl[rank_class]; rate_span := rspan; observed_at := coalesce(obs, now()); read_via := via; rspan := NULL; obs := NULL; via := NULL; RETURN NEXT;
    END IF;
    IF r.ma >= current_setting('autovacuum_multixact_freeze_max_age')::numeric THEN
      kind := 'multixact'; object := format('database %I', r.datname); rank_class := 3;
      current_value := r.ma; limit_value := 2147483648; used_fraction := round(r.ma / 2147483648, 4);
      until_date := NULL; from_date := NULL; state := 'no rate yet'; unknowns := '{}'; "then" := '{}';
      detail := format('multixact age %s: past autovacuum_multixact_freeze_max_age %s', r.ma, current_setting('autovacuum_multixact_freeze_max_age'));
      IF can_hist THEN
        SELECT * INTO pj FROM @extschema@.limit_runway_project('multixact', object, 'reaches wraparound');
        IF FOUND THEN
          state := pj.state; until_date := pj.until_date; rspan := pj.rate_span; detail := detail || pj.suffix;
          IF pj.until_date IS NOT NULL THEN rank_class := 2; END IF;
        END IF;
      END IF;
      rank_label := lbl[rank_class]; rate_span := rspan; observed_at := coalesce(obs, now()); read_via := via; rspan := NULL; obs := NULL; via := NULL; RETURN NEXT;
    END IF;
  END LOOP;
  FOR r IN
    SELECT n.nspname, c.relname, age(c.relfrozenxid)::numeric AS xa,
           coalesce((SELECT option_value::numeric FROM pg_options_to_table(c.reloptions) WHERE option_name = 'autovacuum_freeze_max_age'),
                    current_setting('autovacuum_freeze_max_age')::numeric) AS fmax
      FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
     WHERE c.relkind IN ('r', 'm', 't') AND n.nspname NOT IN ('pg_catalog', 'information_schema')
       AND c.relfrozenxid <> '0'::xid
  LOOP
    IF r.xa > r.fmax THEN
      kind := 'xid'; object := format('%I.%I', r.nspname, r.relname); rank_class := 3;
      current_value := r.xa; limit_value := r.fmax; used_fraction := NULL; until_date := NULL; from_date := NULL;
      state := 'no rate yet'; unknowns := '{}';
      detail := format('xid age %s, past this table''s autovacuum_freeze_max_age %s: an anti-wraparound vacuum is due, whatever autovacuum_enabled says', r.xa, r.fmax);
      "then" := ARRAY['a forced vacuum need not lower the age: it freezes only rows older than vacuum_freeze_min_age'];
      rank_label := lbl[rank_class]; rate_span := rspan; observed_at := coalesce(obs, now()); read_via := via; rspan := NULL; obs := NULL; via := NULL; RETURN NEXT;
    END IF;
  END LOOP;

  -- 0.2: rates need the samples. A reader without SELECT on them gets 0.1's findings and this one gap.
  IF NOT can_hist THEN
    kind := 'history'; object := 'limit_runway_history'; rank_class := 5;
    current_value := NULL; limit_value := NULL; used_fraction := NULL; until_date := NULL; from_date := NULL;
    state := 'not established'; "then" := '{}';
    detail := 'rates and projected dates are not established: this role cannot read limit_runway_history';
    unknowns := ARRAY[detail];
    rank_label := lbl[rank_class]; rate_span := rspan; observed_at := coalesce(obs, now()); read_via := via; rspan := NULL; obs := NULL; via := NULL; RETURN NEXT;
  END IF;

  -- s6: member space is not readable without superuser, and 0.1 does not compute its limit even with it.
  kind := 'multixact'; object := 'member space'; rank_class := 5;
  current_value := NULL; limit_value := NULL; used_fraction := NULL; until_date := NULL; from_date := NULL;
  state := 'not established'; "then" := '{}';
  IF has_function_privilege('pg_ls_dir(text)', 'EXECUTE') THEN
    SELECT count(*) INTO nfiles FROM pg_ls_dir('pg_multixact/members');
    detail := format('%s member segment file(s); the member-space limit is not computed in 0.1', nfiles);
  ELSE
    detail := 'member space cannot be read by this role: listing pg_multixact/members needs superuser, or EXECUTE on pg_ls_dir(text)';
  END IF;
  unknowns := ARRAY[detail]; rank_label := lbl[rank_class]; rate_span := rspan; observed_at := coalesce(obs, now()); read_via := via; rspan := NULL; obs := NULL; via := NULL; RETURN NEXT;

  -- ---------------------------------------------------------------- time-range partitions
  -- s7, s11. A fixed boundary, no rate. Non-time keys are skipped. A DEFAULT partition is not a safety
  -- net: past the bound, rows go there silently, and then block creating the partition they belong in.
  -- 0.9.1: bounds are deparsed with no relation (0). pg_get_expr(relpartbound, partition) opened every
  -- partition and held its lock to the end of the call: 20,000 partitions would fill the lock table
  -- as 0.9.0's key reads did. A bound is constants only, so it needs no column names.
  FOR r IN
    SELECT p.partrelid, n.nspname, c.relname, a.atttypid,
           -- 0.4: both bounds of the partition with the greatest upper bound, read from ONE partition
           -- so the lower and upper belong together and their difference is its exact width. The lower
           -- bound is what limit_runway_command() needs to build the next partition complete. A
           -- partition FROM (MINVALUE) has no quoted lower bound and comes back NULL: no width, so no
           -- command, which is the "runnable or not there at all" rule applied, not a placeholder.
           pb.last_bound, pb.last_from,
           (SELECT pc.oid FROM pg_inherits i JOIN pg_class pc ON pc.oid = i.inhrelid
             WHERE i.inhparent = p.partrelid AND pg_get_expr(pc.relpartbound, 0) = 'DEFAULT') AS default_oid,
           (SELECT bool_or(pg_get_expr(pc.relpartbound, 0) LIKE '%TO (MAXVALUE)')
              FROM pg_inherits i JOIN pg_class pc ON pc.oid = i.inhrelid WHERE i.inhparent = p.partrelid) AS open_ended
      FROM pg_partitioned_table p JOIN pg_class c ON c.oid = p.partrelid JOIN pg_namespace n ON n.oid = c.relnamespace
      JOIN pg_attribute a ON a.attrelid = p.partrelid AND a.attnum = p.partattrs[0]
      LEFT JOIN LATERAL (
        SELECT (regexp_match(pg_get_expr(pc.relpartbound, 0), 'TO \(''([^'']+)''\)'))[1]::timestamptz   AS last_bound,
               (regexp_match(pg_get_expr(pc.relpartbound, 0), 'FROM \(''([^'']+)''\)'))[1]::timestamptz AS last_from
          FROM pg_inherits i JOIN pg_class pc ON pc.oid = i.inhrelid
         WHERE i.inhparent = p.partrelid
           AND pg_get_expr(pc.relpartbound, 0) <> 'DEFAULT'
           AND pg_get_expr(pc.relpartbound, 0) NOT LIKE '%MAXVALUE%'
         ORDER BY 1 DESC
         LIMIT 1
      ) pb ON true
     WHERE p.partstrat = 'r' AND p.partnatts = 1
       AND a.atttypid IN ('timestamptz'::regtype, 'timestamp'::regtype, 'date'::regtype)
  LOOP
    CONTINUE WHEN r.last_bound IS NULL OR r.open_ended;   -- a partition TO (MAXVALUE) has no boundary
    kind := 'partition'; object := format('%I.%I', r.nspname, r.relname);
    current_value := NULL; limit_value := NULL; used_fraction := NULL;
    until_date := r.last_bound; from_date := r.last_from;
    "then" := '{}'; unknowns := '{}';
    IF r.last_bound <= now() THEN
      rank_class := 1; state := 'reached';
      IF r.default_oid IS NULL THEN
        detail := format('the last partition ended at %s: inserts for the present fail now', r.last_bound);
      ELSE
        detail := format('the last partition ended at %s: rows for the present go silently into the DEFAULT', r.last_bound);
      END IF;
    ELSIF r.last_bound <= now() + date_window THEN
      rank_class := 2; state := 'date';
      detail := format('the last partition ends at %s', r.last_bound);
    ELSE
      CONTINUE;
    END IF;
    IF r.default_oid IS NOT NULL THEN
      IF has_table_privilege(r.default_oid, 'SELECT') AND has_schema_privilege(r.nspname, 'USAGE') THEN
        BEGIN
          EXECUTE format('SELECT EXISTS (SELECT 1 FROM %s)', r.default_oid::regclass) INTO hasrows;
          RAISE SQLSTATE 'LR901';   -- 0.9.1: roll this block back, so its locks go now; the values read stay
        EXCEPTION WHEN SQLSTATE 'LR901' THEN
          IF hasrows THEN
            "then" := ARRAY[format('the DEFAULT %s holds rows past the last bound: the partition for their range cannot be created until they are moved', r.default_oid::regclass)];
          END IF;
                  WHEN lock_not_available THEN
          unknowns := ARRAY[format('whether the DEFAULT %s holds rows is not established: it is locked', r.default_oid::regclass)];
        END;
      ELSE
        unknowns := ARRAY[format('whether the DEFAULT %s holds rows is not established: this role cannot read it', r.default_oid::regclass)];
      END IF;
    END IF;
    rank_label := lbl[rank_class]; rate_span := rspan; observed_at := coalesce(obs, now()); read_via := via; rspan := NULL; obs := NULL; via := NULL; RETURN NEXT;
  END LOOP;

  -- ---------------------------------------------------------------- relation size (0.9.0)
  -- A table, index, materialized view or TOAST table cannot grow past 2^32 - 1 blocks: 32 TB at the
  -- default 8 kB block size. Each partition is a relation of its own and is checked on its own; a
  -- partitioned parent has no storage. The size is the main fork's file size from pg_relation_size(),
  -- which reads no table data and needs no grant on it. It is called only where pg_class.relpages
  -- already says at least 1% of the limit, or the relation has never been vacuumed or analyzed
  -- (reltuples < 0), so a database of many small tables costs no file system calls for them.
  -- 0.9.1: the owner of a TOAST table and the table of an index are looked up only for a relation that
  -- is reported. 0.9.0 looked them up in this query for every candidate, and pg_class has no index on
  -- reltoastrelid, so each lookup read all of pg_class: on 20,000 never-analyzed tables with a TOAST
  -- table each, 40,000 candidates times 120,000 rows, and the call outran a 30 s statement_timeout.
  -- 0.9.1: the sizes were read in batches before the sequences (szmap); a relation dropped since the
  -- catalog read, locked past lock_timeout, or a TOAST table of an empty table has no size here and
  -- is passed over.
  relmax := (4294967295::numeric) * bs;
  FOR r IN
    SELECT c.oid, n.nspname, c.relname, c.relkind
      FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
     WHERE c.relkind IN ('r', 'm', 't', 'i')
       AND c.relpersistence <> 't'
       AND (c.relpages::numeric * bs >= relmax / 100 OR c.reltuples < 0)
  LOOP
    cur := (szmap ->> r.oid::text)::numeric;
    CONTINUE WHEN cur IS NULL;
    frac := cur / relmax;
    kind := 'relation size'; object := format('%I.%I', r.nspname, r.relname);
    current_value := cur; limit_value := relmax; from_date := NULL; until_date := NULL; unknowns := '{}';
    "then" := ARRAY[format('a relation cannot pass 4294967295 blocks of %s bytes; %s', bs,
                           CASE r.relkind WHEN 'i' THEN 'a full index refuses inserts into its table'
                                          WHEN 't' THEN 'a full TOAST table refuses new out-of-line values in its table'
                                          ELSE 'a full table refuses inserts and updates that need a new block' END)];
    via := 'file size';
    IF cur >= relmax THEN
      rank_class := 1; used_fraction := NULL; state := 'full';
    ELSIF frac >= min_used
          OR (can_hist AND frac >= sample_thr
              AND EXISTS (SELECT 1 FROM @extschema@.limit_runway_project('relation size', object, 'is full') p
                           WHERE p.until_date <= now() + date_window)) THEN
      rank_class := 3; used_fraction := round(frac, 4); state := 'no rate yet';
    ELSE
      via := NULL;
      CONTINUE;
    END IF;
    detail := format('%s %s is %s of %s bytes (%s)',
                     CASE r.relkind WHEN 'i' THEN 'index' WHEN 'm' THEN 'materialized view'
                                    WHEN 't' THEN 'TOAST table' ELSE 'table' END,
                     object, cur, relmax, pg_size_pretty(cur))
              || coalesce(CASE r.relkind
                   WHEN 't' THEN (SELECT format(', the TOAST table of %I.%I', tn.nspname, t.relname)
                                    FROM pg_class t JOIN pg_namespace tn ON tn.oid = t.relnamespace
                                   WHERE t.reltoastrelid = r.oid)
                   WHEN 'i' THEN (SELECT format(', on %I.%I', inn.nspname, it.relname)
                                    FROM pg_index i JOIN pg_class it ON it.oid = i.indrelid
                                    JOIN pg_namespace inn ON inn.oid = it.relnamespace WHERE i.indexrelid = r.oid)
                 END, '');
    IF rank_class = 3 AND can_hist THEN
      SELECT * INTO pj FROM @extschema@.limit_runway_project('relation size', object, 'is full');
      IF FOUND THEN
        state := pj.state; until_date := pj.until_date; rspan := pj.rate_span; detail := detail || pj.suffix;
        IF pj.until_date IS NOT NULL THEN rank_class := 2; END IF;
      END IF;
    END IF;
    rank_label := lbl[rank_class]; rate_span := rspan; observed_at := coalesce(obs, now()); read_via := via; rspan := NULL; obs := NULL; via := NULL; RETURN NEXT;
  END LOOP;
  -- 0.10.0: the relations whose file size was left unread when the time budget ran out, as one row.
  IF s_skip > 0 THEN
    kind := 'relation size'; object := 'relations not sized';
    rank_class := 5; state := 'not established'; current_value := NULL; limit_value := NULL;
    used_fraction := NULL; until_date := NULL; from_date := NULL; "then" := '{}';
    detail := format('not checked: the file sizes of %s relation(s) were not read in this call, as limit_runway.time_budget (%s) was reached%s; each other kind is reported as usual',
                     s_skip, tb.budget, CASE WHEN tb.bad_value IS NOT NULL THEN format(', the default, as %L is not an interval of zero or more', tb.bad_value) ELSE '' END);
    unknowns := ARRAY[detail]; via := 'not read';
    rank_label := lbl[rank_class]; rate_span := rspan; observed_at := now(); read_via := via; rspan := NULL; obs := NULL; via := NULL; RETURN NEXT;
  END IF;

  -- ---------------------------------------------------------------- replication slots
  -- s8. With max_slot_wal_keep_size set, invalidation is the limit; unset, the disk is, which this
  -- tool cannot read.
  -- 0.8.0, s21: on PostgreSQL 18 and later, idle_replication_slot_timeout invalidates a slot that has
  -- been inactive longer than the setting, at the first checkpoint after that. It is a fixed date,
  -- inactive_since plus the timeout, for physical and logical slots alike. It does not apply to a slot
  -- that reserves no WAL (restart_lsn is NULL, and those are skipped here already) or to a synced
  -- standby slot (docs/rate.md). Measured on 18.7 and 19.0: such a slot then reads wal_status 'lost'
  -- with invalidation_reason 'idle_timeout'. The columns are read through to_jsonb() so the same body
  -- runs on 14 to 16, which have no inactive_since, invalidation_reason or synced.
  -- pg_settings gives the value in seconds whatever unit it was set in; 0 turns the timeout off.
  idle_to := (SELECT nullif(setting, '0')::bigint * interval '1 second'
                FROM pg_settings WHERE name = 'idle_replication_slot_timeout'
                 AND current_setting('server_version_num')::int >= 180000);
  -- As the server shows it ('1h', '7d'), for the sentences.
  idle_txt := CASE WHEN idle_to IS NOT NULL THEN current_setting('idle_replication_slot_timeout') END;
  FOR r IN
    SELECT s.slot_name, s.slot_type, s.active, s.wal_status, s.safe_wal_size,
           pg_wal_lsn_diff(CASE WHEN pg_is_in_recovery() THEN pg_last_wal_replay_lsn() ELSE pg_current_wal_lsn() END, s.restart_lsn) AS retained,
           (to_jsonb(s) ->> 'inactive_since')::timestamptz AS inactive_since,
           to_jsonb(s) ->> 'invalidation_reason' AS invalidation_reason,
           coalesce((to_jsonb(s) ->> 'synced')::boolean, false) AS synced
      FROM pg_replication_slots s WHERE s.restart_lsn IS NOT NULL OR s.wal_status = 'lost'
  LOOP
    kind := 'replication slot'; object := r.slot_name; until_date := NULL; from_date := NULL; "then" := '{}'; unknowns := '{}';
    current_value := r.retained; limit_value := NULL; used_fraction := NULL;
    -- The date idle_replication_slot_timeout gives this slot, where it applies.
    idle_at := CASE WHEN idle_to IS NOT NULL AND NOT r.active AND NOT r.synced AND r.inactive_since IS NOT NULL
                    THEN r.inactive_since + idle_to END;
    IF r.wal_status = 'lost' THEN
      rank_class := 1; state := 'invalidated';
      detail := format('slot %s has been invalidated: its consumer must be rebuilt', r.slot_name);
      IF r.invalidation_reason IS NOT NULL THEN
        "then" := ARRAY[format('invalidation_reason is %s', r.invalidation_reason)];
      END IF;
    ELSIF r.wal_status = 'unreserved' THEN
      rank_class := 1; state := 'about to be invalidated';
      detail := format('slot %s has passed max_slot_wal_keep_size: the next checkpoint invalidates it', r.slot_name);
    ELSIF idle_at IS NOT NULL AND idle_at <= now() THEN
      rank_class := 1; state := 'about to be invalidated'; until_date := idle_at;
      detail := format('slot %s has been inactive since %s, past idle_replication_slot_timeout (%s): the next checkpoint invalidates it',
                       r.slot_name, to_char(r.inactive_since, 'YYYY-MM-DD HH24:MI'), idle_txt);
    ELSIF r.safe_wal_size IS NOT NULL AND NOT r.active THEN
      rank_class := 3; state := 'no rate yet'; limit_value := r.safe_wal_size + r.retained;
      used_fraction := round(r.retained / nullif(r.safe_wal_size + r.retained, 0), 4);
      detail := format('inactive slot %s: %s bytes of WAL left before it is invalidated', r.slot_name, r.safe_wal_size);
      CONTINUE WHEN used_fraction < min_used AND (idle_at IS NULL OR idle_at > now() + date_window);
      IF can_hist THEN
        SELECT * INTO pj FROM @extschema@.limit_runway_project('replication slot', object, 'is invalidated');
        IF FOUND THEN
          state := pj.state; until_date := pj.until_date; rspan := pj.rate_span; detail := detail || pj.suffix;
          IF pj.until_date IS NOT NULL THEN rank_class := 2; END IF;
        END IF;
      END IF;
      -- The idle timeout is the date when it comes first, or when the WAL has no date at all.
      IF idle_at IS NOT NULL AND idle_at <= now() + date_window AND (until_date IS NULL OR idle_at < until_date) THEN
        rank_class := 2; state := 'date'; until_date := idle_at; rspan := NULL;   -- a fixed date, no rate behind it
        detail := detail || format('; idle_replication_slot_timeout (%s) invalidates it at the first checkpoint after %s, sooner than the WAL runs out',
                                   idle_txt, to_char(idle_at, 'YYYY-MM-DD HH24:MI'));
      ELSIF idle_at IS NOT NULL THEN
        "then" := ARRAY[format('idle_replication_slot_timeout (%s) invalidates it at the first checkpoint after %s', idle_txt, to_char(idle_at, 'YYYY-MM-DD HH24:MI'))];
      END IF;
    ELSIF r.safe_wal_size IS NULL AND NOT r.active THEN
      IF idle_at IS NOT NULL AND idle_at <= now() + date_window THEN
        rank_class := 2; state := 'date'; until_date := idle_at;
        detail := format('inactive slot %s, inactive since %s, is invalidated by idle_replication_slot_timeout (%s) at the first checkpoint after %s',
                         r.slot_name, to_char(r.inactive_since, 'YYYY-MM-DD HH24:MI'), idle_txt, to_char(idle_at, 'YYYY-MM-DD HH24:MI'));
        "then" := ARRAY['until then it retains WAL with max_slot_wal_keep_size unset, and the disk holding pg_wal, which this tool cannot read, is the other limit'];
      ELSE
        rank_class := 5; state := 'not established';
        detail := format('inactive slot %s retains %s bytes of WAL with max_slot_wal_keep_size unset: nothing invalidates it, and the limit is the disk holding pg_wal, which this tool cannot read', r.slot_name, r.retained);
        unknowns := ARRAY[detail];
        IF idle_at IS NOT NULL THEN
          detail := format('inactive slot %s retains %s bytes of WAL with max_slot_wal_keep_size unset: idle_replication_slot_timeout (%s) invalidates it at the first checkpoint after %s, and until then the limit is the disk holding pg_wal, which this tool cannot read',
                           r.slot_name, r.retained, idle_txt, to_char(idle_at, 'YYYY-MM-DD HH24:MI'));
          unknowns := ARRAY[detail];
        END IF;
      END IF;
    ELSE
      CONTINUE;
    END IF;
    rank_label := lbl[rank_class]; rate_span := rspan; observed_at := coalesce(obs, now()); read_via := via; rspan := NULL; obs := NULL; via := NULL; RETURN NEXT;
  END LOOP;

  -- ---------------------------------------------------------------- connections
  -- s10. A peak against a limit, not a rate. Per role and per database too. Superusers are exempt from
  -- both of those.
  -- Without pg_read_all_stats a role sees other sessions with their type, user and database hidden, so
  -- every count would read low, down to 0 of N: not established, rather than "fine". Measured on 14 and 18.
  -- 0.8.0, s22: the peak over limit_runway.peak_window (default 7 days) from the connection samples in
  -- limit_runway_history, where there are any and this role can read them; the count now where there
  -- are none, worded "current, not a peak" as before. An hourly sample misses a five-minute storm, so
  -- limit_runway_sample_connections() is meant to run every minute (docs/history.md). The share is
  -- against today's limit, so a limit raised since the peak lowers it, and it never passes 100%.
  -- The contract for readers: state 'peak' is the one state whose current_value is the window's peak
  -- (which includes now); 'full' and 'current, not a peak' carry the count now.
  IF NOT pg_has_role(current_user, 'pg_read_all_stats', 'MEMBER') THEN
    kind := 'connections'; object := 'server, roles and databases'; rank_class := 5; state := 'not established';
    current_value := NULL; limit_value := NULL; used_fraction := NULL; until_date := NULL; from_date := NULL; "then" := '{}';
    detail := 'connection counts are not established: without pg_read_all_stats this role cannot see which sessions are client connections, or whose';
    unknowns := ARRAY[detail];
    rank_label := lbl[rank_class]; rate_span := rspan; observed_at := coalesce(obs, now()); read_via := via; rspan := NULL; obs := NULL; via := NULL; RETURN NEXT;
  ELSE
    reserved := nullif(current_setting('reserved_connections', true), '')::int;
    FOR r IN
      SELECT 'server' AS k, NULL::name AS name,
             current_setting('max_connections')::int - current_setting('superuser_reserved_connections')::int - coalesce(reserved, 0) AS lim,
             (SELECT count(*) FROM pg_stat_activity WHERE backend_type = 'client backend') AS used
      UNION ALL
      SELECT 'role', rolname, rolconnlimit, (SELECT count(*) FROM pg_stat_activity WHERE usename = rolname AND backend_type = 'client backend')
        FROM pg_roles WHERE rolconnlimit >= 0 AND NOT rolsuper
      UNION ALL
      SELECT 'database', datname, datconnlimit, (SELECT count(*) FROM pg_stat_activity a WHERE a.datname = d.datname AND a.backend_type = 'client backend')
        FROM pg_database d WHERE datconnlimit >= 0
    LOOP
      CONTINUE WHEN r.lim <= 0;
      kind := 'connections'; object := CASE WHEN r.k = 'server' THEN 'server' ELSE format('%s %I', r.k, r.name) END;
      until_date := NULL; from_date := NULL; unknowns := '{}';
      pk := NULL; pk_at := NULL; pk_obj := object;
      IF can_hist THEN
        SELECT h.position, h.sampled_at INTO pk, pk_at
          FROM @extschema@.limit_runway_history h
         WHERE h.kind = 'connections' AND h.object = pk_obj AND h.sampled_at >= now() - peak_win
         ORDER BY h.position DESC, h.sampled_at DESC LIMIT 1;
      END IF;
      -- The higher of the peak and now: a storm in progress counts before the next sample.
      IF pk IS NULL OR r.used >= pk THEN pk_now := true; ELSE pk_now := false; END IF;
      current_value := CASE WHEN pk_now THEN r.used ELSE pk END;
      limit_value := r.lim;
      used_fraction := round(least(current_value, r.lim) / r.lim::numeric, 4);
      CONTINUE WHEN used_fraction < min_used;
      rank_class := CASE WHEN r.used >= r.lim THEN 1 ELSE 4 END;
      th := CASE WHEN r.k = 'server' THEN
                 CASE WHEN reserved IS NULL THEN ARRAY['reserved_connections does not exist before PostgreSQL 16: only superuser_reserved_connections is held back'] ELSE '{}' END
            ELSE ARRAY['superusers are exempt from this limit'] END;
      IF rank_class = 1 THEN
        -- Full now is about now: the count, not the peak, so that state 'peak' alone marks a row
        -- whose current_value is a peak (readers compute headroom from it).
        state := 'full'; current_value := r.used; used_fraction := 1;
        detail := CASE WHEN r.k = 'server' THEN format('%s of %s connections for ordinary roles in use', r.used, r.lim)
                       ELSE format('%s of %s connections in use: new sessions are refused', r.used, r.lim) END;
      ELSIF pk IS NULL THEN
        state := 'current, not a peak';
        detail := CASE WHEN r.k = 'server' THEN format('%s of %s connections for ordinary roles in use', r.used, r.lim)
                       ELSE format('%s of %s connections in use', r.used, r.lim) END;
        th := th || 'no connection samples in the peak window: schedule limit_runway_sample_connections() every minute to report the peak rather than the count now'::text;
      ELSE
        state := 'peak';
        -- 0.9.0: observed_at is when the peak was sampled, since current_value is that sample.
        obs := CASE WHEN pk_now THEN now() ELSE pk_at END;
        detail := format('%s of %s connections%s at the peak over the last %s (%s), %s in use now',
                         current_value, r.lim, CASE WHEN r.k = 'server' THEN ' for ordinary roles' ELSE '' END,
                         peak_win, CASE WHEN pk_now THEN 'now' ELSE to_char(pk_at, 'YYYY-MM-DD HH24:MI') END, r.used);
        IF current_value >= r.lim THEN
          detail := detail || ': new sessions were refused at the peak';
        END IF;
        IF current_value > r.lim THEN
          th := th || format('the peak, %s, is above today''s limit of %s: the limit was lowered since', current_value, r.lim);
        END IF;
      END IF;
      IF peak_bad IS NOT NULL THEN
        th := th || format('limit_runway.peak_window is %L, not a positive interval: the default, 7 days, is used', peak_bad);
      END IF;
      "then" := th;
      rank_label := lbl[rank_class]; rate_span := rspan; observed_at := coalesce(obs, now()); read_via := via; rspan := NULL; obs := NULL; via := NULL; RETURN NEXT;
    END LOOP;
  END IF;

  -- ---------------------------------------------------------------- slots, WAL senders, prepared transactions (0.9.0)
  -- Three server-wide counts against their settings. Full, a new standby or logical subscriber cannot
  -- get a slot, a new standby or base backup cannot get a WAL sender, and PREPARE TRANSACTION is
  -- refused. Each is the count now; nothing samples them, so they rank by the share used, after any
  -- date. The kinds are new and plural ('replication slots', 'wal senders', 'prepared transactions')
  -- with object 'server', so they never meet the per-slot 'replication slot' rows. A setting of 0 turns
  -- the feature off and gives no row.
  FOR r IN
    SELECT 'replication slots' AS k, current_setting('max_replication_slots')::numeric AS l,
           (SELECT count(*) FROM pg_replication_slots)::numeric AS u, NULL::timestamptz AS o,
           'max_replication_slots' AS g
    UNION ALL
    SELECT 'wal senders', current_setting('max_wal_senders')::numeric,
           (SELECT count(*) FROM pg_stat_get_wal_senders())::numeric, NULL, 'max_wal_senders'
    UNION ALL
    SELECT 'prepared transactions', current_setting('max_prepared_transactions')::numeric,
           (SELECT count(*) FROM pg_prepared_xacts)::numeric, (SELECT min(prepared) FROM pg_prepared_xacts),
           'max_prepared_transactions'
  LOOP
    CONTINUE WHEN r.l <= 0;
    frac := least(r.u, r.l) / r.l;
    CONTINUE WHEN frac < min_used;
    kind := r.k; object := 'server'; current_value := r.u; limit_value := r.l;
    used_fraction := round(frac, 4); until_date := NULL; from_date := NULL; unknowns := '{}'; "then" := '{}';
    IF r.u >= r.l THEN
      rank_class := 1; state := 'full';
    ELSE
      rank_class := 4; state := 'in use';
    END IF;
    detail := format('%s of %s %s in use (%s)', r.u, r.l, r.k, r.g)
              || CASE WHEN r.u >= r.l THEN
                   CASE r.k WHEN 'replication slots' THEN ': a new slot is refused'
                            WHEN 'wal senders' THEN ': a new standby, subscriber or base backup is refused'
                            ELSE ': PREPARE TRANSACTION is refused' END
                 ELSE '' END;
    IF r.k = 'prepared transactions' AND r.o IS NOT NULL THEN
      "then" := ARRAY[format('the oldest was prepared at %s; until it is committed or rolled back it keeps its locks and holds back vacuum',
                             to_char(r.o, 'YYYY-MM-DD HH24:MI'))];
    ELSIF r.k = 'replication slots' THEN
      "then" := ARRAY['the replication slot rows show which slots are inactive and could be dropped'];
    END IF;
    rank_label := CASE WHEN rank_class = 1 THEN lbl[1] ELSE 'in use' END; rate_span := rspan; observed_at := coalesce(obs, now()); read_via := via; rspan := NULL; obs := NULL; via := NULL; RETURN NEXT;
  END LOOP;

  -- ---------------------------------------------------------------- the lock table (0.10.0)
  -- PostgreSQL 14 to 19. When the shared lock table (and, before 19, the spare shared memory) is used
  -- up, any session that needs one more lock fails with "out of shared memory", whatever it was doing,
  -- and so does every new connection: measured on 14 to 19, psql could not even connect (s28). This
  -- call cannot run at that moment, so the moment is seen through the minute sampler: the peak over
  -- limit_runway.peak_window, as for connections, or the count now where there are no samples. Read from pg_locks, never a table (limit_runway_lock_table()). The share is
  -- against the size the server reserved at start; a count past it is still possible, in spare shared
  -- memory, so that is reported as past its size rather than as full.
  SELECT * INTO lt FROM @extschema@.limit_runway_lock_table();
  pk := NULL; pk_at := NULL;
  IF can_hist THEN
    SELECT h.position, h.sampled_at INTO pk, pk_at FROM @extschema@.limit_runway_history h
     WHERE h.kind = 'lock table' AND h.object = 'server' AND h.sampled_at >= now() - peak_win
     ORDER BY h.position DESC, h.sampled_at DESC LIMIT 1;
  END IF;
  pk_now := pk IS NULL OR lt.entries >= pk;
  cur := CASE WHEN pk_now THEN lt.entries ELSE pk END;
  IF lt.capacity > 0 AND least(cur, lt.capacity) / lt.capacity >= min_used THEN
    kind := 'lock table'; object := 'server'; current_value := cur; limit_value := lt.capacity;
    used_fraction := round(least(cur, lt.capacity) / lt.capacity, 4); until_date := NULL; from_date := NULL; unknowns := '{}';
    th := ARRAY[format('the size is max_locks_per_transaction (%s) x the %s server processes and prepared transactions it is reserved for; raising it needs a restart, and every standby must be set at least as high',
                       current_setting('max_locks_per_transaction'), round(lt.capacity / current_setting('max_locks_per_transaction')::numeric))];
    IF lt.top_pid IS NOT NULL THEN
      th := th || format('process %s holds %s of the %s entries now%s', lt.top_pid, lt.top_locks, lt.holders,
                         coalesce((SELECT format(' (%s, %s, %s)', a.usename, coalesce(quote_literal(nullif(a.application_name, '')), 'no application_name'), a.state)
                                     FROM pg_stat_activity a WHERE a.pid = lt.top_pid AND a.usename IS NOT NULL), ''));
    END IF;
    IF lt.entries >= lt.capacity AND current_setting('server_version_num')::int >= 190000 THEN
      -- 19 allocates every shared hash table in full at start and never grows one (shmem_hash.c), so
      -- the size is the limit: measured on 19.0, the lock after max_locks_per_transaction x
      -- (MaxBackends + max_prepared_transactions) failed, and so did every new connection.
      rank_class := 1; state := 'full';
      detail := format('%s of %s entries in the shared lock table now: full; any session that needs one more lock, and every new connection, fails with "out of shared memory"',
                       lt.entries, lt.capacity);
    ELSIF lt.entries >= lt.capacity THEN
      -- 14 to 18 let the table grow into the server's spare shared memory. Measured at default settings,
      -- the failure came at 1.65 (14 to 17) to 1.71 (18) times the reserved size, but the spare memory
      -- is shared with everything else that grows, so no fixed point can be promised.
      rank_class := 1; state := 'past its size';
      detail := format('%s of %s entries in the shared lock table now: past the size reserved at start, in spare shared memory; when that runs out, any session that needs one more lock, and every new connection, fails with "out of shared memory"',
                       lt.entries, lt.capacity);
    ELSIF pk IS NULL THEN
      rank_class := 4; state := 'current, not a peak';
      detail := format('%s of %s entries in the shared lock table in use now', lt.entries, lt.capacity);
      th := th || 'no lock table samples in the peak window: schedule limit_runway_sample_connections() every minute to report the peak rather than the count now'::text;
    ELSE
      rank_class := 4; state := 'peak';
      obs := CASE WHEN pk_now THEN now() ELSE pk_at END;
      detail := format('%s of %s entries in the shared lock table at the peak over the last %s (%s), %s now',
                       cur, lt.capacity, peak_win, CASE WHEN pk_now THEN 'now' ELSE to_char(pk_at, 'YYYY-MM-DD HH24:MI') END, lt.entries);
      IF cur >= lt.capacity THEN
        detail := detail || CASE WHEN current_setting('server_version_num')::int >= 190000
                                 THEN ': full at the peak, when new locks and new connections failed'
                                 ELSE ': past the size reserved at start at the peak' END;
      END IF;
    END IF;
    "then" := th;
    rank_label := lbl[rank_class]; rate_span := rspan; observed_at := coalesce(obs, now()); read_via := via; rspan := NULL; obs := NULL; via := NULL; RETURN NEXT;
  END IF;

  -- ---------------------------------------------------------------- the NOTIFY queue (0.10.0)
  -- One queue for the server. A listening session that does not read, most often one left idle in a
  -- transaction, holds every message after its position, and once the queue is full every transaction
  -- that sent a NOTIFY fails at COMMIT (s29). The peak from the minute sampler, or the share now.
  -- No view shows which sessions LISTEN, or how far each has read; the server knows, and names the
  -- furthest-behind process in a WARNING to the session that sends a NOTIFY once the queue is half full.
  -- What pg_stat_activity does show, measured on 14 to 19, is the two ways a listener holds the queue:
  --   left idle in a transaction: state 'idle in transaction', and messages wait until it ends;
  --   its client not reading: the backend is delivering messages and blocks on the socket, so it reads
  --     state 'idle' with wait_event ClientWrite, a transaction open and backend_xmin set, which no
  --     ordinary idle session shows. That one is named as the holder;
  -- an idle-in-transaction session is named as a candidate only, since whether it listens is not
  -- visible. Reading other sessions' state needs pg_read_all_stats; without it the row says so.
  SELECT * INTO nq FROM @extschema@.limit_runway_notify_queue();
  pk := NULL; pk_at := NULL;
  IF can_hist THEN
    SELECT h.position, h.sampled_at INTO pk, pk_at FROM @extschema@.limit_runway_history h
     WHERE h.kind = 'notify queue' AND h.object = 'server' AND h.sampled_at >= now() - peak_win
     ORDER BY h.position DESC, h.sampled_at DESC LIMIT 1;
  END IF;
  pk_now := pk IS NULL OR nq.pages >= pk;
  cur := CASE WHEN pk_now THEN nq.pages ELSE pk END;
  IF nq.max_pages > 0 AND least(cur, nq.max_pages) / nq.max_pages >= min_used THEN
    kind := 'notify queue'; object := 'server'; current_value := cur; limit_value := nq.max_pages;
    used_fraction := round(least(cur, nq.max_pages) / nq.max_pages, 4); until_date := NULL; from_date := NULL; unknowns := '{}';
    th := '{}';
    IF nq.pages >= nq.max_pages THEN
      rank_class := 1; state := 'full';
      detail := format('the NOTIFY queue is full (%s of %s pages): every transaction that sends a NOTIFY fails at COMMIT', nq.pages, nq.max_pages);
    ELSIF pk IS NULL THEN
      rank_class := 4; state := 'current, not a peak';
      detail := format('%s of %s pages of the NOTIFY queue in use now (%s%%)', nq.pages, nq.max_pages, round(100 * nq.used, 1));
      th := th || 'no NOTIFY queue samples in the peak window: schedule limit_runway_sample_connections() every minute to report the peak rather than the share now'::text;
    ELSE
      rank_class := 4; state := 'peak';
      obs := CASE WHEN pk_now THEN now() ELSE pk_at END;
      detail := format('%s of %s pages of the NOTIFY queue at the peak over the last %s (%s), %s now',
                       cur, nq.max_pages, peak_win, CASE WHEN pk_now THEN 'now' ELSE to_char(pk_at, 'YYYY-MM-DD HH24:MI') END, nq.pages);
    END IF;
    IF nq.pages > 0 THEN
      IF pg_has_role(current_user, 'pg_read_all_stats', 'MEMBER') THEN
        nh := 0;
        FOR hr IN
          SELECT a.pid, a.usename, coalesce(quote_literal(nullif(a.application_name, '')), 'no application_name') AS app,
                 a.state, a.xact_start, (a.state = 'idle' AND a.wait_event = 'ClientWrite' AND a.xact_start IS NOT NULL) AS stuck
            FROM pg_stat_activity a
           WHERE a.backend_type = 'client backend' AND a.pid <> pg_backend_pid()
             AND ((a.state = 'idle' AND a.wait_event = 'ClientWrite' AND a.xact_start IS NOT NULL)
                  OR a.state LIKE 'idle in transaction%')
           ORDER BY 6 DESC, a.xact_start, a.pid
           LIMIT 3
        LOOP
          nh := nh + 1;
          th := th || CASE WHEN hr.stuck
                           THEN format('process %s (%s, %s) is a listener whose client is not reading: it has been delivering notifications since %s and is blocked writing to its client, so the queue cannot be emptied past it',
                                       hr.pid, hr.usename, hr.app, to_char(hr.xact_start, 'YYYY-MM-DD HH24:MI:SS'))
                           ELSE format('process %s (%s, %s) has been %s since %s: if it listens, the queue cannot be emptied until that transaction ends',
                                       hr.pid, hr.usename, hr.app, hr.state, to_char(hr.xact_start, 'YYYY-MM-DD HH24:MI:SS')) END;
        END LOOP;
        IF nh = 0 THEN
          th := th || 'no session is idle in a transaction or blocked delivering notifications now: the server log''s WARNING "NOTIFY queue is ...% full" names the process furthest behind'::text;
        ELSE
          th := th || 'the server log''s WARNING "NOTIFY queue is ...% full" names the process furthest behind'::text;
        END IF;
      ELSE
        unknowns := ARRAY['which session holds the queue back is not established: without pg_read_all_stats this role cannot see other sessions'' state'];
      END IF;
    END IF;
    "then" := th;
    rank_label := lbl[rank_class]; rate_span := rspan; observed_at := coalesce(obs, now()); read_via := via; rspan := NULL; obs := NULL; via := NULL; RETURN NEXT;
  END IF;

  -- ---------------------------------------------------------------- TOAST value IDs (0.10.0)
  -- Each TOAST table holds at most about 4 billion values stored out of line (s30). Estimated, never
  -- counted (limit_runway_toast_values()), and the estimate's method is in read_via. The catalog filter
  -- comes first: the chunk count is the most values there can be, so a TOAST table whose reltuples is
  -- under the threshold is never opened, nor one under 1% of the IDs whatever min_used says, so a call
  -- with min_used 0 does not list every table that stores anything out of line (as relation size has a
  -- floor of 1%). A TOAST table that was never vacuumed (reltuples < 0) is
  -- skipped rather than have its file read: autovacuum vacuums a TOAST table on inserts alone (13 and
  -- later), long before it holds a share of 4 billion values, and a server with many empty TOAST tables
  -- would otherwise pay one file system call and one lock for each.
  FOR r IN
    SELECT c.oid, format('%I.%I', n.nspname, c.relname) AS obj
      FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace JOIN pg_class tc ON tc.oid = c.reltoastrelid
     WHERE c.relkind IN ('r', 'm') AND c.relpersistence <> 't'
       AND tc.reltuples >= greatest(least(min_used, sample_thr), 0.01) * 4294950912
  LOOP
    -- 0.10.0: past the time budget the sample is not taken, and the chunk count alone would overstate
    -- the values, so the table is left for a later call and counted in one row below.
    IF clock_timestamp() >= tb.deadline THEN
      tv_skip := tv_skip + 1;
      IF tv_skip <= 5 THEN tv_names := tv_names || r.obj; END IF;
      CONTINUE;
    END IF;
    SELECT * INTO tv FROM @extschema@.limit_runway_toast_values(r.oid, true);
    CONTINUE WHEN tv.est_values IS NULL;
    frac := tv.est_values / 4294950912;
    kind := 'toast values'; object := r.obj; current_value := tv.est_values; limit_value := 4294950912;
    from_date := NULL; until_date := NULL; unknowns := '{}'; via := 'estimate: ' || tv.how;
    "then" := ARRAY['each new value takes the next free ID from the server-wide OID counter, and an ID already in the TOAST table costs one more index lookup, so inserts slow down as it fills; IDs are never renumbered, so the way out is to move rows to a new table or into partitions, each with its own TOAST table'];
    IF frac >= 1 THEN
      rank_class := 1; used_fraction := NULL; state := 'full';
    ELSIF frac >= min_used
          OR (can_hist AND frac >= sample_thr
              AND EXISTS (SELECT 1 FROM @extschema@.limit_runway_project('toast values', object, 'runs out') p
                           WHERE p.until_date <= now() + date_window)) THEN
      rank_class := 3; used_fraction := round(frac, 4); state := 'no rate yet';
    ELSE
      via := NULL;
      CONTINUE;
    END IF;
    detail := format('about %s of %s TOAST value IDs used in %s, an estimate (%s chunks)', tv.est_values, 4294950912, object, tv.chunks);
    IF rank_class = 3 AND can_hist THEN
      SELECT * INTO pj FROM @extschema@.limit_runway_project('toast values', object, 'runs out');
      IF FOUND THEN
        state := pj.state; until_date := pj.until_date; rspan := pj.rate_span; detail := detail || pj.suffix;
        IF pj.until_date IS NOT NULL THEN rank_class := 2; END IF;
      END IF;
    END IF;
    rank_label := lbl[rank_class]; rate_span := rspan; observed_at := coalesce(obs, now()); read_via := via; rspan := NULL; obs := NULL; via := NULL; RETURN NEXT;
  END LOOP;
  IF tv_skip > 0 THEN
    kind := 'toast values'; object := 'TOAST tables not sampled';
    rank_class := 5; state := 'not established'; current_value := NULL; limit_value := NULL;
    used_fraction := NULL; until_date := NULL; from_date := NULL; "then" := '{}';
    detail := format('not checked: %s TOAST table(s) past 1%% of their value IDs were not sampled in this call, as limit_runway.time_budget (%s) was reached%s, among them %s',
                     tv_skip, tb.budget, CASE WHEN tb.bad_value IS NOT NULL THEN format(', the default, as %L is not an interval of zero or more', tb.bad_value) ELSE '' END, array_to_string(tv_names, ', '));
    unknowns := ARRAY[detail]; via := 'not read';
    rank_label := lbl[rank_class]; rate_span := rspan; observed_at := now(); read_via := via; rspan := NULL; obs := NULL; via := NULL; RETURN NEXT;
  END IF;

  -- ---------------------------------------------------------------- columns (0.10.0)
  -- A table can have at most 1600 columns, and a dropped column still counts: it keeps its attribute
  -- number, and ADD COLUMN takes the next one, so a table altered often reaches the limit while it looks
  -- small (s31). pg_class.relnatts is that count, dropped columns included. Catalog only. A partition
  -- has its own count; ADD COLUMN on the parent fails if any partition is full. Never under 160 (10%),
  -- whatever min_used says, so min_used 0 does not give every table a row.
  FOR r IN
    SELECT format('%I.%I', n.nspname, c.relname) AS obj, c.relkind, c.relnatts::numeric AS natts,
           (SELECT count(*) FROM pg_attribute a WHERE a.attrelid = c.oid AND a.attnum > 0 AND a.attisdropped) AS dropped
      FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
     WHERE c.relkind IN ('r', 'p', 'f') AND c.relnatts >= greatest(min_used, 0.1) * 1600
       AND n.nspname NOT IN ('pg_catalog', 'information_schema')
  LOOP
    kind := 'columns'; object := r.obj; current_value := r.natts; limit_value := 1600;
    used_fraction := round(least(r.natts, 1600) / 1600, 4); until_date := NULL; from_date := NULL; unknowns := '{}';
    "then" := ARRAY['VACUUM FULL and CLUSTER keep the dropped columns'' numbers; only a new table, filled from this one, starts the count again'];
    IF r.natts >= 1600 THEN
      rank_class := 1; state := 'full';
      detail := format('%s has %s columns, %s of them dropped: ADD COLUMN fails', r.obj, r.natts, r.dropped);
    ELSE
      rank_class := 4; state := 'in use';
      detail := format('%s has used %s of 1600 column numbers, %s of them by dropped columns', r.obj, r.natts, r.dropped);
    END IF;
    rank_label := CASE WHEN rank_class = 1 THEN lbl[1] ELSE 'in use' END; rate_span := rspan; observed_at := coalesce(obs, now()); read_via := via; rspan := NULL; obs := NULL; via := NULL; RETURN NEXT;
  END LOOP;

  -- ---------------------------------------------------------------- lock fast-path overflow (PostgreSQL 19+)
  -- PostgreSQL 19 keeps cluster-wide cumulative lock counters in pg_stat_lock. Read them only when
  -- the server is 19 or later and the view exists; PostgreSQL 14 to 18 never read the view and their
  -- findings are unchanged. A non-zero fastpath_exceeded since stats_reset means relation locks
  -- overflowed the per-backend fast-path slots into the shared lock table, so max_locks_per_transaction
  -- is the lever. waits and wait_time are carried as context, not as the trigger.
  IF current_setting('server_version_num')::int >= 190000
     AND to_regclass('pg_catalog.pg_stat_lock') IS NOT NULL THEN
    BEGIN
      EXECUTE 'SELECT coalesce(sum(fastpath_exceeded), 0)::numeric,
                      coalesce(sum(waits), 0)::numeric,
                      coalesce(sum(wait_time), 0)::numeric,
                      max(stats_reset)
                 FROM pg_catalog.pg_stat_lock'
         INTO lock_fp, lock_waits, lock_wait_ms, lock_reset;
      IF lock_fp > 0 THEN
        kind := 'locks'; object := 'server'; rank_class := 4; rank_label := 'observed pressure';
        current_value := lock_fp; limit_value := NULL; used_fraction := NULL;
        until_date := NULL; from_date := NULL; state := 'fast-path overflow';
        detail := format('%s lock acquisition(s) since stats_reset %s could not use a per-backend fast-path slot (%s wait(s) longer than deadlock_timeout, total wait_time %s ms); max_locks_per_transaction (currently %s) is the lever: raise it to give the overflow locks room in the shared lock table',
                         lock_fp, coalesce(lock_reset::text, 'unknown'), lock_waits,
                         round(lock_wait_ms::numeric, 1), current_setting('max_locks_per_transaction'));
        "then" := ARRAY['fast-path slots are per backend; max_locks_per_transaction sizes them and the shared lock table, and changing it needs a restart'];
        unknowns := '{}';
        rate_span := rspan; observed_at := coalesce(obs, now()); read_via := via; rspan := NULL; obs := NULL; via := NULL; RETURN NEXT;
      END IF;
    EXCEPTION WHEN insufficient_privilege THEN
      kind := 'locks'; object := 'server'; rank_class := 5; rank_label := lbl[rank_class];
      current_value := NULL; limit_value := NULL; used_fraction := NULL;
      until_date := NULL; from_date := NULL; state := 'not established';
      detail := 'lock statistics are not established: this role cannot read pg_stat_lock';
      "then" := '{}'; unknowns := ARRAY[detail];
      rate_span := rspan; observed_at := coalesce(obs, now()); read_via := via; rspan := NULL; obs := NULL; via := NULL; RETURN NEXT;
    END;
  END IF;

  -- ---------------------------------------------------------------- passwords
  -- s9. A fixed date, no rate. Expiry refuses password logins only.
  FOR r IN
    SELECT rolname, rolvaliduntil FROM pg_roles
     WHERE rolcanlogin AND rolvaliduntil IS NOT NULL AND rolvaliduntil <> 'infinity'
       AND rolvaliduntil <= now() + date_window
  LOOP
    kind := 'password'; object := format('role %I', r.rolname); current_value := NULL; limit_value := NULL;
    used_fraction := NULL; until_date := r.rolvaliduntil; from_date := NULL; unknowns := '{}';
    "then" := ARRAY['logins that do not use a password are not affected: trust, peer and certificate logins still work'];
    IF r.rolvaliduntil <= now() THEN
      rank_class := 1; state := 'expired'; detail := format('the password of %I has expired', r.rolname);
    ELSE
      rank_class := 2; state := 'date'; detail := format('the password of %I expires at %s', r.rolname, r.rolvaliduntil);
    END IF;
    rank_label := lbl[rank_class]; rate_span := rspan; observed_at := coalesce(obs, now()); read_via := via; rspan := NULL; obs := NULL; via := NULL; RETURN NEXT;
  END LOOP;
END
$fn$;

COMMENT ON FUNCTION @extschema@.limit_runway_findings(numeric, interval) IS
  'Every limit worth reporting, with its finding state (failing now, a date, no rate yet or not moving, a peak, not established), current value, limit, share used where meaningful, secondary facts in "then" and gaps in "unknowns". Never a negative count and never more than 100% used. Since 0.2, a projected date where limit_runway_history holds two samples in one unbroken series that moved. Since 0.4, a partition finding also carries from_date, the last partition''s lower bound, so the width is exact for limit_runway_command(). Since 0.8.0, connection rows are the peak over limit_runway.peak_window (default 7 days) where limit_runway_sample_connections() has recorded samples, and on PostgreSQL 18 and later an inactive slot carries the date idle_replication_slot_timeout invalidates it. Since 0.9.0, no projected date until the samples behind it span limit_runway.min_span (default 1 day), and rate_span gives that span; observed_at says when current_value was read and read_via how; and four kinds are new: key (an integer key with no sequence, read through its index), relation size (2^32 - 1 blocks), and the server-wide counts replication slots, wal senders and prepared transactions. Since 0.10.0, four more: lock table (the shared lock table, as a peak where limit_runway_sample_connections() has samples), notify queue (the NOTIFY queue, the same way), toast values (an estimate of the values a table stores out of line, against about 4 billion IDs) and columns (attribute numbers used, dropped columns included, against 1600). Also since 0.10.0, the optional per-relation reads (file sizes, behind-the-data reads, key reads, TOAST samples) stop at limit_runway_time_budget() (limit_runway.time_budget, default 20 s, or two thirds of statement_timeout), and what was left is one not-established row per kind. Read-only.';


-- ---------------------------------------------------------------- keys with nothing to watch
-- 0.6.0 named every integer key with no sequence here, because none was read. Since 0.9.0
-- limit_runway_findings() reads such a key through the btree index that leads with it, so this lists only
-- the keys that still cannot be watched, and why: no such index (the table is never scanned), or no
-- grant for this role. Partitions are covered by their parent and are no longer listed on their own.
-- Same row type as 0.6.0, so a role granted it keeps the grant. Catalog only; no table is read.
CREATE FUNCTION @extschema@.limit_runway_unwatched()
RETURNS TABLE (
  object   text,
  key_kind text,
  coltype  text,
  reason   text
)
LANGUAGE sql STABLE
SET search_path = pg_catalog, pg_temp
-- 0.9.1: no JIT. Its catalog queries are estimated costly on a large catalog, and compiling them
-- took 0.6 s each on 20,000 tables, longer than running them.
SET jit = off
SET lock_timeout = '1s'
AS $$
  SELECT k.object, k.key_kind, k.coltype,
         CASE WHEN k.not_counter IS NOT NULL THEN 'no sequence, and not a counter: ' || k.not_counter
              ELSE 'no sequence, and not watched: ' || k.reason END
    FROM @extschema@.limit_runway_keys(true) k
   WHERE k.reason IS NOT NULL OR k.not_counter IS NOT NULL
   ORDER BY 1, 2
$$;

COMMENT ON FUNCTION @extschema@.limit_runway_unwatched() IS
  'Integer columns in a primary key or unique index that have no sequence and that '
  'limit_runway_findings() does not watch: no valid btree index leads with the column, this role has no '
  'grant on it, or (0.9.1) it is not a counter, being a later column of a composite key or holding values '
  'spread like a hash or random number. Since 0.9.0 the other keys without a sequence are read through '
  'their index and reported as kind ''key''. Reads only index ends, as limit_runway_findings() does.';

-- 0.10.0: kind and detail break the last ties, so the same findings always come in the same order. Up
-- to 0.9.x two rows with the same object (the server's lock table and its NOTIFY queue, or a database's
-- XID and MultiXact ages) came in whatever order the plan gave, which changed after a major upgrade.
CREATE VIEW @extschema@.limit_runway AS
  SELECT * FROM @extschema@.limit_runway_findings()
   ORDER BY rank_class, until_date NULLS LAST, used_fraction DESC NULLS LAST, object, kind, detail;

COMMENT ON VIEW @extschema@.limit_runway IS
  'limit_runway_findings() with its defaults, most urgent first, as docs/ranking.md orders them.';

CREATE FUNCTION @extschema@.limit_runway_text(min_used numeric DEFAULT 0.5,
                                              date_window interval DEFAULT interval '30 days')
RETURNS SETOF text
LANGUAGE sql STABLE
-- 0.8.0: a pinned search_path, so no caller's schema can shadow an operator or function here.
SET search_path = pg_catalog, pg_temp
AS $$
  SELECT format('[%s] %s %s: %s.', f.rank_label, f.kind, f.object, f.detail)
         || coalesce((SELECT ' Then: ' || string_agg(t, '; ') || '.' FROM unnest(f."then") t), '')
         || coalesce((SELECT ' Not established: ' || string_agg(u, '; ') || '.'
                        FROM unnest(f.unknowns) u WHERE u <> f.detail), '')
    FROM @extschema@.limit_runway_findings(min_used, date_window) f
   -- 0.10.0: kind and detail break the last ties (see the view), so the order is always the same.
   ORDER BY f.rank_class, f.until_date NULLS LAST, f.used_fraction DESC NULLS LAST, f.object, f.kind, f.detail
$$;

COMMENT ON FUNCTION @extschema@.limit_runway_text(numeric, interval) IS
  'limit_runway_findings() as one line of text each, most urgent first, in the view''s order (0.10.0: '
  'kind and detail break the last ties, so the same findings always come in the same order).';

-- Closed by default, invoker's rights, as pg_bloat_cause: a role reads what its own privileges allow,
-- and the unknowns say what that hides.
REVOKE EXECUTE ON FUNCTION @extschema@.limit_runway_findings(numeric, interval) FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION @extschema@.limit_runway_text(numeric, interval) FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION @extschema@.limit_runway_unwatched() FROM PUBLIC;

-- ---------------------------------------------------------------- the sampler (0.2)
-- docs/history.md. Runs with the caller's rights, like everything here (the maintainer, 2026-10-11): what it
-- cannot read it does not record, and says so in what it returns, so a series is never pulled down by a
-- role that saw less. It consumes nothing it measures: no pg_current_xact_id(), and the one xid the
-- INSERT takes is the only one per sample (s5). sampled_at is a parameter so fixtures can lay down a
-- series at chosen instants with real consumption between them; scheduled, it is left NULL.
CREATE FUNCTION @extschema@.limit_runway_sample(sampled_at timestamptz DEFAULT NULL)
RETURNS TABLE (kind text, sampled bigint, below_threshold bigint, not_established bigint)
LANGUAGE plpgsql
-- 0.8.0: a pinned search_path, so no caller's schema can shadow an operator or function here.
SET search_path = pg_catalog, pg_temp
-- 0.9.1: no JIT. Its catalog queries are estimated costly on a large catalog, and compiling them
-- took 0.6 s each on 20,000 tables, longer than running them.
SET jit = off
SET lock_timeout = '1s'
AS $fn$
#variable_conflict use_column
DECLARE
  at      timestamptz := coalesce(limit_runway_sample.sampled_at, statement_timestamp());
  thr     numeric := coalesce(nullif(current_setting('limit_runway.sample_min_used', true), '')::numeric, 0.10);
  r       record;
  ks      text[]    := '{}';
  os      text[]    := '{}';
  ps      numeric[] := '{}';
  ls      numeric[] := '{}';
  n_seq   bigint := 0; b_seq bigint := 0; x_seq bigint := 0;
  n_fk    bigint := 0; b_fk  bigint := 0; x_fk  bigint := 0;
  n_db    bigint := 0;
  n_slot  bigint := 0;
  n_key   bigint := 0; b_key bigint := 0; x_key bigint := 0;
  n_rel   bigint := 0; b_rel bigint := 0;
  n_tv    bigint := 0; b_tv  bigint := 0;
  bs      numeric := current_setting('block_size')::numeric;
  pos     numeric;
  lim     numeric;
  szm     jsonb;
BEGIN
  IF NOT has_table_privilege('@extschema@.limit_runway_history', 'INSERT')
     OR NOT has_table_privilege('@extschema@.limit_runway_history', 'SELECT') THEN
    RAISE EXCEPTION USING ERRCODE = 'insufficient_privilege',
      MESSAGE = 'limit_runway_sample() needs SELECT and INSERT on limit_runway_history; nothing was sampled',
      HINT = 'GRANT SELECT, INSERT ON limit_runway_history TO the role that runs the sample (INSTALL.md).';
  END IF;

  -- Sequences: from the threshold, or always once the key is in the table (answer 4).
  FOR r IN SELECT * FROM @extschema@.limit_runway_sequences() LOOP
    IF NOT r.readable OR r.locked THEN x_seq := x_seq + 1; CONTINUE; END IF;
    pos := r.total - least(r.nleft, r.total); lim := r.total;
    IF pos / lim >= thr
       OR EXISTS (SELECT 1 FROM @extschema@.limit_runway_history h
                   WHERE h.kind = 'sequence' AND h.object = r.object) THEN
      ks := ks || 'sequence'::text; os := os || r.object; ps := ps || pos; ls := ls || lim;
      n_seq := n_seq + 1;
    ELSE
      b_seq := b_seq + 1;
    END IF;
  END LOOP;

  -- Foreign keys narrower than the parent (s4): the parent's value against the child column's maximum.
  -- A parent sequence this role cannot read is not established, never a position of 0.
  FOR r IN
    SELECT cn.nspname AS child_schema, c.relname AS child_tbl, ca.attname AS child_col,
           ca.atttypid AS child_type, s.oid AS seq_oid, ps.last_value
      FROM pg_constraint con
      JOIN pg_class c ON c.oid = con.conrelid JOIN pg_namespace cn ON cn.oid = c.relnamespace
      JOIN pg_class p ON p.oid = con.confrelid
      -- One row per column pair. A composite foreign key is read pair by pair, so the int4 child
      -- column against a bigint parent column is found rather than skipped. conkey[1] alone missed
      -- every composite key in silence (0.5.2).
      JOIN LATERAL unnest(con.conkey, con.confkey) AS k(child_attnum, parent_attnum) ON true
      JOIN pg_attribute ca ON ca.attrelid = con.conrelid AND ca.attnum = k.child_attnum
      JOIN pg_attribute pa ON pa.attrelid = con.confrelid AND pa.attnum = k.parent_attnum
      JOIN pg_depend d ON d.refobjid = p.oid AND d.refobjsubid = pa.attnum AND d.deptype IN ('a', 'i')
                      AND d.classid = 'pg_class'::regclass
      JOIN pg_class s ON s.oid = d.objid AND s.relkind = 'S'
      JOIN pg_sequences ps ON ps.schemaname = (SELECT nspname FROM pg_namespace WHERE oid = s.relnamespace)
                          AND ps.sequencename = s.relname
     WHERE con.contype = 'f'
       AND ca.atttypid IN ('int2'::regtype, 'int4'::regtype)
       AND pa.atttypid IN ('int4'::regtype, 'int8'::regtype) AND ca.atttypid <> pa.atttypid
  LOOP
    IF NOT has_sequence_privilege(r.seq_oid, 'SELECT') THEN x_fk := x_fk + 1; CONTINUE; END IF;
    lim := CASE r.child_type WHEN 'int2'::regtype THEN 32767 ELSE 2147483647 END;
    pos := coalesce(r.last_value, 0);
    IF pos / lim >= thr
       OR EXISTS (SELECT 1 FROM @extschema@.limit_runway_history h
                   WHERE h.kind = 'foreign key'
                     AND h.object = format('%I.%I.%I', r.child_schema, r.child_tbl, r.child_col)) THEN
      ks := ks || 'foreign key'::text; os := os || format('%I.%I.%I', r.child_schema, r.child_tbl, r.child_col);
      ps := ps || pos; ls := ls || lim; n_fk := n_fk + 1;
    ELSE
      b_fk := b_fk + 1;
    END IF;
  END LOOP;

  -- XID and MultiXact age, per database, always: a handful of rows, and the rate is wanted long before
  -- the age reaches a threshold.
  FOR r IN SELECT datname, age(datfrozenxid)::numeric AS xa, mxid_age(datminmxid)::numeric AS ma
             FROM pg_database WHERE datallowconn LOOP
    ks := ks || ARRAY['xid', 'multixact']; os := os || ARRAY[format('database %I', r.datname), format('database %I', r.datname)];
    ps := ps || ARRAY[r.xa, r.ma]; ls := ls || ARRAY[2147483648::numeric, 2147483648::numeric];
    n_db := n_db + 1;
  END LOOP;

  -- Slots with max_slot_wal_keep_size set: retained WAL against retained plus what is left. Unset, the
  -- limit is the disk, which this tool cannot read, so there is nothing to project to.
  FOR r IN SELECT slot_name, safe_wal_size,
                  pg_wal_lsn_diff(CASE WHEN pg_is_in_recovery() THEN pg_last_wal_replay_lsn()
                                       ELSE pg_current_wal_lsn() END, restart_lsn) AS retained
             FROM pg_replication_slots
            WHERE restart_lsn IS NOT NULL AND safe_wal_size IS NOT NULL LOOP
    ks := ks || 'replication slot'::text; os := os || r.slot_name::text;
    ps := ps || r.retained; ls := ls || (r.retained + r.safe_wal_size);
    n_slot := n_slot + 1;
  END LOOP;

  -- 0.9.0: keys without a sequence, read through the end of the index that leads with them, from the
  -- threshold or once already sampled, as sequences are. A key that cannot be read is counted as not
  -- established and never recorded as a position.
  FOR r IN SELECT * FROM @extschema@.limit_runway_keys(true) WHERE not_counter IS NULL LOOP
    IF r.reason IS NOT NULL THEN x_key := x_key + 1; CONTINUE; END IF;
    pos := greatest(coalesce(r.max_value, 0), 0); lim := r.typmax;
    IF pos / lim >= thr
       OR EXISTS (SELECT 1 FROM @extschema@.limit_runway_history h
                   WHERE h.kind = 'key' AND h.object = r.object) THEN
      ks := ks || 'key'::text; os := os || r.object; ps := ps || pos; ls := ls || lim;
      n_key := n_key + 1;
    ELSE
      b_key := b_key + 1;
    END IF;
  END LOOP;

  -- 0.9.0: relation sizes in bytes against 2^32 - 1 blocks, from the threshold or once already sampled.
  -- pg_relation_size() is called only where relpages already reaches the threshold, or the relation was
  -- sampled before, or has never been vacuumed or analyzed.
  -- 0.9.1: the sizes in batches first (limit_runway_relation_sizes()), tables, indexes and
  -- materialized views, then the TOAST tables of the tables that are not empty (see
  -- limit_runway_findings()).
  szm := @extschema@.limit_runway_relation_sizes(ARRAY(
           SELECT c.oid FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
            WHERE c.relkind IN ('r', 'm', 'i') AND c.relpersistence <> 't'
              AND (c.relpages::numeric >= thr * 4294967295::numeric OR c.reltuples < 0
                   OR EXISTS (SELECT 1 FROM @extschema@.limit_runway_history h
                               WHERE h.kind = 'relation size' AND h.object = format('%I.%I', n.nspname, c.relname)))));
  szm := szm || @extschema@.limit_runway_relation_sizes(ARRAY(
           SELECT c.oid FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
             JOIN pg_class o ON o.reltoastrelid = c.oid
            WHERE c.relkind = 't' AND c.relpersistence <> 't'
              AND (c.relpages::numeric >= thr * 4294967295::numeric OR c.reltuples < 0
                   OR EXISTS (SELECT 1 FROM @extschema@.limit_runway_history h
                               WHERE h.kind = 'relation size' AND h.object = format('%I.%I', n.nspname, c.relname)))
              AND coalesce((szm ->> o.oid::text)::numeric, 1) > 0));
  FOR r IN
    SELECT format('%I.%I', n.nspname, c.relname) AS obj, c.oid
      FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
     WHERE c.relkind IN ('r', 'm', 't', 'i') AND c.relpersistence <> 't'
       AND (c.relpages::numeric * bs >= thr * 4294967295::numeric * bs OR c.reltuples < 0
            OR EXISTS (SELECT 1 FROM @extschema@.limit_runway_history h
                        WHERE h.kind = 'relation size' AND h.object = format('%I.%I', n.nspname, c.relname)))
  LOOP
    pos := (szm ->> r.oid::text)::numeric;
    CONTINUE WHEN pos IS NULL;
    lim := 4294967295::numeric * bs;
    IF pos / lim >= thr
       OR EXISTS (SELECT 1 FROM @extschema@.limit_runway_history h
                   WHERE h.kind = 'relation size' AND h.object = r.obj) THEN
      ks := ks || 'relation size'::text; os := os || r.obj; ps := ps || pos; ls := ls || lim;
      n_rel := n_rel + 1;
    ELSE
      b_rel := b_rel + 1;
    END IF;
  END LOOP;

  -- One INSERT for the whole sample. A new epoch whenever the position fell or the limit changed since
  -- the previous sample of the same key: a setval or restore, a cycling sequence's wrap, a column
  -- widened, an age that fell after a freeze. A rate is never fitted across one.
  -- 0.10.0: TOAST value IDs, by the same estimate limit_runway_findings() gives (limit_runway_toast_values()),
  -- from the same threshold. The catalog filter first: the chunk count is the most values there can be.
  FOR r IN
    SELECT c.oid, format('%I.%I', n.nspname, c.relname) AS obj
      FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace JOIN pg_class tc ON tc.oid = c.reltoastrelid
     WHERE c.relkind IN ('r', 'm') AND c.relpersistence <> 't'
       AND (tc.reltuples >= thr * 4294950912
            OR format('%I.%I', n.nspname, c.relname) IN (SELECT h.object FROM @extschema@.limit_runway_history h
                                                          WHERE h.kind = 'toast values'))
  LOOP
    SELECT est_values INTO pos FROM @extschema@.limit_runway_toast_values(r.oid, true);
    CONTINUE WHEN pos IS NULL;
    lim := 4294950912;
    IF pos / lim >= thr
       OR EXISTS (SELECT 1 FROM @extschema@.limit_runway_history h
                   WHERE h.kind = 'toast values' AND h.object = r.obj) THEN
      ks := ks || 'toast values'::text; os := os || r.obj; ps := ps || pos; ls := ls || lim;
      n_tv := n_tv + 1;
    ELSE
      b_tv := b_tv + 1;
    END IF;
  END LOOP;

  INSERT INTO @extschema@.limit_runway_history AS h (sampled_at, kind, object, position, limit_value, epoch)
  SELECT at, c.k, c.o, c.p, c.l,
         CASE WHEN prev.epoch IS NULL THEN 0
              WHEN c.p < prev.position OR c.l <> prev.limit_value THEN prev.epoch + 1
              ELSE prev.epoch END
    FROM unnest(ks, os, ps, ls) AS c(k, o, p, l)
    LEFT JOIN LATERAL (
      SELECT x.position, x.limit_value, x.epoch FROM @extschema@.limit_runway_history x
       WHERE x.kind = c.k AND x.object = c.o AND x.sampled_at < at
       ORDER BY x.sampled_at DESC LIMIT 1
    ) prev ON true
  ON CONFLICT DO NOTHING;

  RETURN QUERY VALUES ('sequence'::text, n_seq, b_seq, x_seq),
                      ('foreign key', n_fk, b_fk, x_fk),
                      ('xid', n_db, 0::bigint, 0::bigint),
                      ('multixact', n_db, 0::bigint, 0::bigint),
                      ('replication slot', n_slot, 0::bigint, 0::bigint),
                      ('key', n_key, b_key, x_key),
                      ('relation size', n_rel, b_rel, 0::bigint),
                      ('toast values', n_tv, b_tv, 0::bigint);
END
$fn$;

COMMENT ON FUNCTION @extschema@.limit_runway_sample(timestamptz) IS
  'Append one sample of every limit with a rate to limit_runway_history: sequences and narrow foreign '
  'keys from limit_runway.sample_min_used (default 10%) used or once already sampled, xid and multixact '
  'age per database, slots with max_slot_wal_keep_size set, and since 0.9.0 keys without a sequence '
  '(through their index) and relation sizes, both from the same threshold. Runs with the caller''s rights and '
  'returns, per kind, what it sampled, what was below the threshold, and what it could not read. '
  'Schedule hourly; sampled_at is for fixtures.';

-- One statement, not batches: a function cannot commit between batches, so batching inside one buys
-- nothing (docs/history.md). The sampled_at index bounds it.
CREATE FUNCTION @extschema@.limit_runway_prune(older_than interval DEFAULT interval '35 days')
RETURNS bigint
LANGUAGE sql
-- 0.8.0: a pinned search_path, so no caller's schema can shadow an operator or function here.
SET search_path = pg_catalog, pg_temp
AS $$
  WITH d AS (
    DELETE FROM @extschema@.limit_runway_history
     WHERE sampled_at < statement_timestamp() - older_than
    RETURNING 1
  )
  SELECT count(*) FROM d
$$;

COMMENT ON FUNCTION @extschema@.limit_runway_prune(interval) IS
  'Delete samples older than older_than, default 35 days: a week for the slope and a month of history to '
  'explain a date. Returns how many rows went.';

-- The writer and the pruner are closed like the readers. The three helpers keep the default EXECUTE:
-- limit_runway_findings() calls them with its caller's rights, so a monitoring role granted the readers
-- must be able to call them, and they show nothing the caller's own privileges do not already allow
-- (an unreadable sequence comes back with no figures; the history is behind its own SELECT grant).
REVOKE EXECUTE ON FUNCTION @extschema@.limit_runway_sample(timestamptz) FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION @extschema@.limit_runway_prune(interval) FROM PUBLIC;

-- ---------------------------------------------------------------- connection samples (0.8.0)
-- Connection headroom is a peak, not a slope, and an hourly sample misses a five-minute storm
-- (docs/history.md). This is the light sampler for it, meant to run every minute: it reads
-- pg_stat_activity and the limits only, never a sequence or a table. It keeps the history small by
-- writing a row only when a count is the highest so far in its clock hour, or the first of the hour,
-- or the limit changed: the peak over any window is then the highest row in it, and a quiet hour costs
-- one row per limit. Rows go to limit_runway_history with kind 'connections' and the finding's own
-- object ('server', 'role "x"', 'database "y"'), epoch 0, since no rate is ever fitted to them.
-- Runs with the caller's rights. Without pg_read_all_stats every count would read low, so it records
-- no connection count and says so rather than writing a low peak.
-- 0.10.0: the shared lock table and the NOTIFY queue are peaks too, for the same reason, and are read
-- here by the same rule, as kinds 'lock table' and 'notify queue' with object 'server'. Neither needs
-- pg_read_all_stats, so they are recorded whatever the role. One row per kind is returned.
CREATE FUNCTION @extschema@.limit_runway_sample_connections(sampled_at timestamptz DEFAULT NULL)
RETURNS TABLE (kind text, sampled bigint, below_threshold bigint, not_established bigint)
LANGUAGE plpgsql
-- 0.8.0: a pinned search_path, so no caller's schema can shadow an operator or function here.
SET search_path = pg_catalog, pg_temp
SET lock_timeout = '1s'
AS $fn$
#variable_conflict use_column
DECLARE
  at       timestamptz := coalesce(limit_runway_sample_connections.sampled_at, statement_timestamp());
  reserved int;
  stats    boolean := pg_has_role(current_user, 'pg_read_all_stats', 'MEMBER');
  lt       record;
  nq       record;
  n_c      bigint; s_c bigint;
  n_l      bigint; n_q bigint;
BEGIN
  IF NOT has_table_privilege('@extschema@.limit_runway_history', 'INSERT')
     OR NOT has_table_privilege('@extschema@.limit_runway_history', 'SELECT') THEN
    RAISE EXCEPTION USING ERRCODE = 'insufficient_privilege',
      MESSAGE = 'limit_runway_sample_connections() needs SELECT and INSERT on limit_runway_history; nothing was sampled',
      HINT = 'GRANT SELECT, INSERT ON limit_runway_history TO the role that runs the sample (INSTALL.md).';
  END IF;

  -- 0.10.0: the lock table and the NOTIFY queue, read here once a minute too. Neither needs
  -- pg_read_all_stats: pg_locks and pg_notification_queue_usage() show every session's share to any role.
  SELECT * INTO lt FROM @extschema@.limit_runway_lock_table();
  SELECT * INTO nq FROM @extschema@.limit_runway_notify_queue();
  reserved := nullif(current_setting('reserved_connections', true), '')::int;
  WITH c(k, o, p, l) AS (
    SELECT 'connections'::text, 'server'::text,
           (SELECT count(*) FROM pg_stat_activity WHERE backend_type = 'client backend')::numeric,
           (current_setting('max_connections')::int - current_setting('superuser_reserved_connections')::int
              - coalesce(reserved, 0))::numeric
     WHERE stats
    UNION ALL
    SELECT 'connections', format('role %I', rolname),
           (SELECT count(*) FROM pg_stat_activity WHERE usename = rolname AND backend_type = 'client backend')::numeric,
           rolconnlimit::numeric
      FROM pg_roles WHERE rolconnlimit > 0 AND NOT rolsuper AND stats
    UNION ALL
    SELECT 'connections', format('database %I', datname),
           (SELECT count(*) FROM pg_stat_activity a WHERE a.datname = d.datname AND a.backend_type = 'client backend')::numeric,
           datconnlimit::numeric
      FROM pg_database d WHERE datconnlimit > 0 AND stats
    UNION ALL
    SELECT 'lock table', 'server', lt.entries, lt.capacity WHERE lt.capacity > 0
    UNION ALL
    SELECT 'notify queue', 'server', nq.pages, nq.max_pages WHERE nq.max_pages > 0
  ), w AS (
    INSERT INTO @extschema@.limit_runway_history AS h (sampled_at, kind, object, position, limit_value, epoch)
    SELECT at, c.k, c.o, c.p, c.l, 0
      FROM c
      LEFT JOIN LATERAL (
        SELECT max(x.position) AS top,
               (array_agg(x.limit_value ORDER BY x.sampled_at DESC))[1] AS last_limit
          FROM @extschema@.limit_runway_history x
         WHERE x.kind = c.k AND x.object = c.o
           AND x.sampled_at >= date_trunc('hour', at) AND x.sampled_at < at
      ) b ON true
     WHERE b.top IS NULL OR c.p > b.top OR c.l <> b.last_limit
    ON CONFLICT DO NOTHING
    RETURNING h.kind
  )
  SELECT (SELECT count(*) FROM w WHERE w.kind = 'connections'), (SELECT count(*) FROM c WHERE c.k = 'connections'),
         (SELECT count(*) FROM w WHERE w.kind = 'lock table'), (SELECT count(*) FROM w WHERE w.kind = 'notify queue')
    INTO n_c, s_c, n_l, n_q;

  RETURN QUERY VALUES ('connections'::text, n_c, s_c - n_c, CASE WHEN stats THEN 0 ELSE 1 END::bigint),
                      ('lock table', n_l, 1 - n_l, 0::bigint),
                      ('notify queue', n_q, 1 - n_q, 0::bigint);
END
$fn$;

COMMENT ON FUNCTION @extschema@.limit_runway_sample_connections(timestamptz) IS
  'Record client connection counts for the server and for every role and database with a connection '
  'limit, and (0.10.0) the shared lock table and the NOTIFY queue, in limit_runway_history under kinds '
  '''connections'', ''lock table'' and ''notify queue'', for the peaks limit_runway_findings() reports over '
  'limit_runway.peak_window (default 7 days). Writes a row only for a new high in the clock hour, the '
  'first sample of the hour, or a changed limit. Connection counts need pg_read_all_stats, or none is '
  'recorded and its row returns not_established = 1; the lock table and the queue need no grant. '
  'Schedule every minute; sampled_at is for fixtures. Returns one row per kind.';

REVOKE EXECUTE ON FUNCTION @extschema@.limit_runway_sample_connections(timestamptz) FROM PUBLIC;


-- ===================================================================================================
-- 0.3.0: the Detect stage. Alert on the projected date, one escalation per halving of the window.
-- docs/command.md is the authority for the ladder, the tier labels and the payload keys.
-- ===================================================================================================

-- State, one row per subject per channel, holding the urgency last notified. It is the high-water mark
-- the contract requires: escalation compares against this, never against the previous sample, so a date
-- that moves closer without crossing an edge stays silent.
CREATE TABLE @extschema@.limit_runway_alert (
  channel        text        NOT NULL,
  subject        text        NOT NULL,
  kind           text        NOT NULL,
  object         text        NOT NULL,
  event          text        NOT NULL,
  urgency        integer     NOT NULL,
  notified_at    timestamptz NOT NULL DEFAULT now(),
  notified_count integer     NOT NULL DEFAULT 0,
  PRIMARY KEY (channel, subject)
);

COMMENT ON TABLE @extschema@.limit_runway_alert IS
  'One row per limit per channel, holding the urgency last notified: the high-water mark escalation '
  'compares against, so a condition that moves without crossing an edge stays silent. Managed by '
  'limit_runway_notify(); you should never need to touch it.';

-- The ladder, in one place. A single monotonic number, so escalation is one comparison and the scale
-- can change under it: a row with no rate yet is urgent by the share used, and the same row once it has
-- a date is urgent by the time left. 7 failing now; 6 under a day; 5 under three; 4 under seven; 3 under
-- fifteen; 2 inside the window, which is the onset edge; 0 is nothing worth saying. The numbers are
-- deliberately the same shape as pg_lock_tree's doubling, read backwards: each step is roughly twice as
-- bad as the last, so the notifications stay logarithmic rather than firing on every sample.
CREATE FUNCTION @extschema@.limit_runway_urgency(
  p_rank_class    integer,
  p_until_date    timestamptz,
  p_used_fraction numeric,
  p_within        interval)
RETURNS integer
LANGUAGE sql STABLE
-- 0.8.0: a pinned search_path, so no caller's schema can shadow an operator or function here.
SET search_path = pg_catalog, pg_temp
AS $$
  SELECT CASE
    WHEN p_rank_class = 1 THEN 7
    WHEN p_until_date IS NOT NULL THEN
      CASE
        WHEN p_until_date - now() < interval '1 day'     THEN 6
        WHEN p_until_date - now() < interval '3 days'    THEN 5
        WHEN p_until_date - now() < interval '7 days'    THEN 4
        WHEN p_until_date - now() < interval '15 days'   THEN 3
        WHEN p_until_date - now() < p_within             THEN 2
        ELSE 0
      END
    WHEN p_used_fraction IS NOT NULL THEN
      -- Halving the remaining headroom: 0.5 used, 0.75, 0.875. The same geometric idea as the window
      -- ladder, applied to the quantity a peak or a no-rate-yet row actually has an edge in.
      CASE
        WHEN p_used_fraction >= 0.875 THEN 6
        WHEN p_used_fraction >= 0.75  THEN 5
        WHEN p_used_fraction >= 0.5   THEN 4
        ELSE 0
      END
    ELSE 0
  END
$$;

COMMENT ON FUNCTION @extschema@.limit_runway_urgency(integer, timestamptz, numeric, interval) IS
  'The urgency of one finding on one monotonic scale: 7 failing now, 6 under a day, 5 under three, 4 '
  'under seven, 3 under fifteen, 2 inside the window, 0 nothing. A pure function of a finding, so the '
  'ladder lives in one place and both the sender and the resolver read it the same way. A finding the '
  'tool could not establish has no used_fraction and no date, so it is 0: a gap is not an event.';

CREATE FUNCTION @extschema@.limit_runway_notify(
  channel  text     DEFAULT 'limit_runway',
  within   interval DEFAULT interval '30 days',
  min_used numeric  DEFAULT 0.5)
RETURNS bigint
LANGUAGE plpgsql
-- 0.8.0: a pinned search_path, so no caller's schema can shadow an operator or function here.
SET search_path = pg_catalog, pg_temp
-- A monitor never waits behind a lock, and reading a finding can wait for one. Same guard as the view.
SET lock_timeout = '1s'
AS $fn$
DECLARE
  ch      text := channel;
  f       record;
  subj    text;
  u       integer;
  prev    integer;
  ev      text;
  -- The two escalation keys of the shared contract. level is the notification count read AFTER
  -- the increment: 1 at onset, prior + 1 at each escalation. previous_level is that minus one,
  -- so it is null at onset and the previous level at every escalation.
  new_level  integer;
  prev_level integer;
  raised  bigint := 0;
  payload text;
BEGIN
  FOR f IN SELECT * FROM @extschema@.limit_runway_findings(min_used)
  LOOP
    u := @extschema@.limit_runway_urgency(f.rank_class, f.until_date, f.used_fraction, within);
    CONTINUE WHEN u = 0;   -- nothing worth saying: not established, or outside the window
    subj := f.kind || ' ' || f.object;
    SELECT a.urgency INTO prev FROM @extschema@.limit_runway_alert a
     WHERE a.channel = ch AND a.subject = subj;
    IF NOT FOUND THEN
      INSERT INTO @extschema@.limit_runway_alert
        (channel, subject, kind, object, event, urgency, notified_count)
      VALUES (ch, subj, f.kind, f.object, 'alerting', u, 1);
      ev := 'alerting';
      new_level  := 1;
      prev_level := NULL;
    ELSIF u > prev THEN
      -- Materially worse than at the LAST notification, never than the previous sample. A date only
      -- gets closer, so the previous-sample comparison would be true on every sample.
      --
      -- The event stays 'alerting': the contract carries an escalation on the same event and tells
      -- it apart by previous_level. 'escalated' is reserved and sent by no tool. level is the count
      -- read AFTER the increment, so RETURNING gives it directly rather than a second read.
      UPDATE @extschema@.limit_runway_alert
         SET event = 'alerting', urgency = u, notified_at = now(), notified_count = notified_count + 1
       WHERE limit_runway_alert.channel = ch AND limit_runway_alert.subject = subj
      RETURNING notified_count INTO new_level;
      ev := 'alerting';
      prev_level := new_level - 1;
    ELSE
      CONTINUE;   -- same severity or better: silent, which is the whole point
    END IF;
    payload := json_build_object(
      'tool', 'pg_limit_runway', 'channel', ch, 'event', ev, 'subject', subj,
      'sampled_at', now(), 'kind', f.kind, 'object', f.object,
      'level', new_level, 'previous_level', prev_level,
      'tier', CASE WHEN u >= 6 THEN 'act' WHEN u >= 4 THEN 'schedule' ELSE 'plan' END,
      'until_date', f.until_date,
      'days_left', CASE WHEN f.until_date IS NOT NULL
                        THEN round(extract(epoch FROM f.until_date - now()) / 86400, 1) END,
      'state', f.state, 'summary', f.detail)::text;
    PERFORM pg_notify(ch, payload);
    raised := raised + 1;
  END LOOP;
  RETURN raised;
END
$fn$;

COMMENT ON FUNCTION @extschema@.limit_runway_notify(text, interval, numeric) IS
  'Raise a NOTIFY on channel when a hard limit crosses into within (default 30 days), again on each '
  'halving of the window (15, 7, 3, 1 days), and once per subject. Returns how many it raised, so zero '
  'is the normal result. Schedule it beside limit_runway_sample().';

CREATE FUNCTION @extschema@.limit_runway_notify_resolved(
  channel  text     DEFAULT 'limit_runway',
  within   interval DEFAULT '30 days',
  min_used numeric  DEFAULT 0.5)
RETURNS bigint
LANGUAGE plpgsql
-- 0.8.0: a pinned search_path, so no caller's schema can shadow an operator or function here.
SET search_path = pg_catalog, pg_temp
SET lock_timeout = '1s'
AS $fn$
DECLARE
  ch      text := channel;
  s       record;
  u       integer;
  raised  bigint := 0;
  payload text;
BEGIN
  FOR s IN SELECT * FROM @extschema@.limit_runway_alert a WHERE a.channel = ch
  LOOP
    SELECT @extschema@.limit_runway_urgency(f.rank_class, f.until_date, f.used_fraction, within)
      INTO u
      FROM @extschema@.limit_runway_findings(min_used) f
     WHERE f.kind = s.kind AND f.object = s.object;
    IF u IS NULL THEN
      u := 0;   -- the limit is gone from the findings, so it is as clear as a date that moved out
    END IF;
    CONTINUE WHEN u > 0;   -- still standing: a resolution notice with no matching clear is noise
    payload := json_build_object(
      'tool', 'pg_limit_runway', 'channel', ch, 'event', 'cleared', 'subject', s.subject,
      'sampled_at', now(), 'kind', s.kind, 'object', s.object,
      -- The last level the incident reached. previous_level is deliberately absent on cleared.
      'level', s.notified_count)::text;
    DELETE FROM @extschema@.limit_runway_alert a WHERE a.channel = ch AND a.subject = s.subject;
    PERFORM pg_notify(ch, payload);
    raised := raised + 1;
  END LOOP;
  RETURN raised;
END
$fn$;

COMMENT ON FUNCTION @extschema@.limit_runway_notify_resolved(text, interval, numeric) IS
  'Raise one cleared NOTIFY per subject that had alerted and no longer crosses into within, then '
  'forget its state so the same limit approaching again alerts from onset. Run it beside '
  'limit_runway_notify() with the same thresholds.';

REVOKE EXECUTE ON FUNCTION @extschema@.limit_runway_notify(text, interval, numeric) FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION @extschema@.limit_runway_notify_resolved(text, interval, numeric) FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION @extschema@.limit_runway_urgency(integer, timestamptz, numeric, interval) FROM PUBLIC;

-- ===================================================================================================
-- 0.4.0: the Act stage. One runnable statement per finding, the least destructive that can work.
-- docs/command.md is the authority for the shape and the three tiers; docs/act.md for each statement.
-- ===================================================================================================

-- The statement per limit kind, and the row carries its cost in the same row rather than in a note the
-- reader may not reach: "the least destructive" is not "free", and a widening rewrites a table under
-- ACCESS EXCLUSIVE while a database VACUUM (FREEZE) is every table in it. Read-only: it returns text.
--
-- Why the finding is the only input. object is the same qualified name limit_runway_findings() prints,
-- so the command is a format() over it and not a second catalog lookup. The names in it are already
-- quoted, because the finder builds it with %I, so the derivation recovers them with parse_ident() and
-- quotes each exactly once: applying %I to a part that is already quoted produces """Mixed""" rather
-- than "Mixed". The sequence kind is the one that needs care: object is the COLUMN when a column fills
-- the sequence (three parts) and the sequence when none does (two), and the command branches on that.
--
-- Why the partition finding grew by a column. Every other kind carries enough in its finding to build a
-- complete statement. A partition finding gave only the last upper bound, so the next partition's width
-- was unknown; from_date, the last partition's lower bound, makes it exact and the command complete.
-- A partition with no lower bound (FROM MINVALUE) still produces no row, on the first rule: runnable,
-- or not there at all.
--
-- Why the tier is limit_runway_urgency() and not a second ladder. The three labels are the coarse
-- grouping of the same ladder the sender uses, so a date under a day is 'act' in both, and a limit
-- inside the window that is not yet urgent is 'plan'. Only the tier is returned; the exact edge stays
-- the sender's business.

-- limit_runway_command_row(): the derivation for ONE finding, on the finding's own fields. It is
-- factored out so the statement for a kind a test cannot build inside one transaction (an xid age, a
-- lost replication slot, a MultiXact age) can still be pinned: test/04 calls it with a synthetic
-- finding. It is internal, REVOKEd from PUBLIC below and not documented for callers; the public
-- limit_runway_command() is the finding-shaped wrapper.
CREATE FUNCTION @extschema@.limit_runway_command_row(
  p_rank_class    integer,
  p_kind          text,
  p_object        text,
  p_until_date    timestamptz,
  p_from_date     timestamptz,
  p_used_fraction numeric,
  -- 0.9.0: the finding's limit, for the kinds whose statement depends on it (a key's type, a setting's
  -- new value). Appended with a default, so a six-argument call still reads the same.
  p_limit_value   numeric DEFAULT NULL)
RETURNS TABLE (
  tier    text,
  command text,
  note    text
)
LANGUAGE sql STABLE
-- 0.8.0: a pinned search_path, so no caller's schema can shadow an operator or function here.
SET search_path = pg_catalog, pg_temp
AS $$
  WITH x AS (
    SELECT @extschema@.limit_runway_urgency(p_rank_class, p_until_date, p_used_fraction,
                                            interval '30 days') AS u
  )
  SELECT CASE WHEN x.u >= 6 THEN 'act' WHEN x.u >= 4 THEN 'schedule' ELSE 'plan' END AS tier,
         CASE p_kind
           WHEN 'sequence' THEN
             CASE WHEN coalesce(array_length(pi.parts, 1), 0) >= 3
                  THEN format('ALTER TABLE %I.%I ALTER COLUMN %I TYPE bigint;',
                              pi.parts[1], pi.parts[2], pi.parts[3])
                  ELSE format('ALTER SEQUENCE %I.%I AS bigint;', pi.parts[1], pi.parts[2]) END
           WHEN 'foreign key' THEN
             format('ALTER TABLE %I.%I ALTER COLUMN %I TYPE bigint;',
                    pi.parts[1], pi.parts[2], pi.parts[3])
           WHEN 'key' THEN
             format('ALTER TABLE %I.%I ALTER COLUMN %I TYPE bigint;',
                    pi.parts[1], pi.parts[2], pi.parts[3])
           WHEN 'replication slots' THEN format('ALTER SYSTEM SET max_replication_slots = %s;', p_limit_value * 2)
           WHEN 'wal senders' THEN format('ALTER SYSTEM SET max_wal_senders = %s;', p_limit_value * 2)
           WHEN 'prepared transactions' THEN format('ALTER SYSTEM SET max_prepared_transactions = %s;', p_limit_value * 2)
           -- 0.10.0: the setting that sizes the lock table, doubled; the finding's limit is the table's size.
           WHEN 'lock table' THEN format('ALTER SYSTEM SET max_locks_per_transaction = %s;',
                                         current_setting('max_locks_per_transaction')::int * 2)
           WHEN 'xid' THEN
             CASE WHEN p_object LIKE 'database %' THEN 'VACUUM (FREEZE);'
                  ELSE format('VACUUM (FREEZE) %s;', p_object) END
           WHEN 'multixact' THEN 'VACUUM (FREEZE);'
           WHEN 'partition' THEN
             -- FROM the last upper bound, TO the same plus the last partition's width, in the same
             -- schema as the parent. Named for the new lower bound's date, since the finding does not
             -- carry the last partition's name. The name is quoted once with the suffix inside the
             -- quotes, so a mixed-case table gets "Events Tbl_20260301" and not "Events Tbl"_20260301.
             format('CREATE TABLE %I.%I PARTITION OF %I.%I FOR VALUES FROM (%L) TO (%L);',
                    pi.parts[1], pi.parts[2] || '_' || to_char(p_until_date, 'YYYYMMDD'),
                    pi.parts[1], pi.parts[2],
                    p_until_date, p_until_date + (p_until_date - p_from_date))
           WHEN 'replication slot' THEN format('SELECT pg_drop_replication_slot(%L);', p_object)
           WHEN 'connections' THEN
             'SELECT pg_terminate_backend(pid) FROM pg_stat_activity WHERE backend_type = ''client backend'' AND state = ''idle'' AND pid <> pg_backend_pid();'
           WHEN 'password' THEN
             format('ALTER ROLE %s VALID UNTIL %L;', substring(p_object from 6), now() + interval '1 year')
         END AS command,
         CASE p_kind
           WHEN 'sequence' THEN
             CASE WHEN coalesce(array_length(pi.parts, 1), 0) >= 3
                  THEN 'rewrites the whole table under ACCESS EXCLUSIVE; the only step that raises the column''s limit'
                  ELSE 'raises the sequence''s own ceiling; if a column fills it, that column is the real limit and must widen too' END
           WHEN 'foreign key' THEN 'rewrites the child table under ACCESS EXCLUSIVE; the parent key is already wide'
           WHEN 'key' THEN 'rewrites the whole table under ACCESS EXCLUSIVE, and the application that numbers the key must accept bigint values; foreign keys that reference it must widen too'
           WHEN 'replication slots' THEN 'takes effect only after a restart; dropping a slot nobody uses frees one at once and is the cheaper step when one is inactive'
           WHEN 'wal senders' THEN 'takes effect only after a restart, and every standby of this server must then be set at least as high before it restarts'
           WHEN 'prepared transactions' THEN 'takes effect only after a restart, and every standby must be set at least as high; it does not end the transactions already prepared, which COMMIT PREPARED or ROLLBACK PREPARED does'
           WHEN 'lock table' THEN 'takes effect only after a restart, and every standby must be set at least as high before it restarts; it costs shared memory for every server process, and a session that takes thousands of locks, such as one touching every partition, is the other way out'
           WHEN 'xid' THEN
             CASE WHEN p_object LIKE 'database %'
                  THEN 'every table in the database; the least destructive step that lowers the age, and it is not cheap. Run it outside a transaction block'
                  ELSE 'freezes only rows past vacuum_freeze_min_age; it need not lower the age if the old rows are not yet eligible. Run it outside a transaction block' END
           WHEN 'multixact' THEN 'as the xid case: every table in the database, outside a transaction block. The member-space limit is not established, so it has no command'
           WHEN 'partition' THEN 'creates the next partition, its width the same as the last one''s; inserts for that range fail, or land in the DEFAULT, until it exists'
           WHEN 'replication slot' THEN 'the consumer must be rebuilt from a fresh base backup; the slot is already invalidated or about to be'
           WHEN 'connections' THEN 'frees idle client connections only; superusers are exempt from the limit, and busy sessions are left alone'
           WHEN 'password' THEN 'a new expiry date, never a password; a role whose logins do not use a password is unaffected'
         END AS note
    FROM x
    -- The names are recovered from the finding's object, which the finder already built with %I, and
    -- quoted once more below. CASE keeps parse_ident() lazy: it runs only for the kinds that split the
    -- object into names, so a slot name or a 'database xid' object is never handed to it.
    LEFT JOIN LATERAL (
      SELECT CASE WHEN p_kind IN ('sequence', 'foreign key', 'partition', 'key')
                  THEN parse_ident(p_object) END AS parts
    ) pi ON true
   -- No statement where the finding does not carry what it needs: a partition with no lower bound has
   -- no width, so it returns no row rather than a placeholder (docs/act.md, rule 1).
   WHERE CASE p_kind
           WHEN 'partition' THEN p_from_date IS NOT NULL AND p_until_date IS NOT NULL
           WHEN 'locks' THEN false
           -- 0.9.0: no wider integer type than bigint, and no one statement shrinks a relation.
           WHEN 'key' THEN coalesce(p_limit_value < 9223372036854775807, false)
           WHEN 'relation size' THEN false
           WHEN 'replication slots' THEN p_limit_value IS NOT NULL
           WHEN 'wal senders' THEN p_limit_value IS NOT NULL
           WHEN 'prepared transactions' THEN p_limit_value IS NOT NULL
           -- 0.10.0: no one statement empties the NOTIFY queue (the listener that holds it must read or go),
           -- renumbers TOAST value IDs, or takes back dropped columns' numbers.
           WHEN 'notify queue' THEN false
           WHEN 'toast values' THEN false
           WHEN 'columns' THEN false
           ELSE true
         END
$$;

COMMENT ON FUNCTION @extschema@.limit_runway_command_row(integer, text, text, timestamptz, timestamptz, numeric, numeric) IS
  'Internal: the tier, statement and cost for ONE finding, on the finding''s own fields, so a kind a '
  'test cannot build inside one transaction can still be pinned with a synthetic row. Not for callers; '
  'REVOKEd from PUBLIC. limit_runway_command() is the finding-shaped wrapper.';

-- limit_runway_command(): one row per finding that needs action, with the least destructive runnable
-- statement for it. A finding whose state is not established carries no command, so it is not returned:
-- a gap is not something to act on. Read-only: it returns text, and pasting it is the reader's choice.
CREATE FUNCTION @extschema@.limit_runway_command(min_used numeric DEFAULT 0.5)
RETURNS TABLE (
  tier    text,   -- 'plan' | 'schedule' | 'act', from docs/command.md
  kind    text,
  object  text,
  command text,   -- one runnable statement, always the least destructive that can work
  note    text    -- the cost, or why this is not the fix
)
LANGUAGE sql STABLE
-- 0.8.0: a pinned search_path, so no caller's schema can shadow an operator or function here.
SET search_path = pg_catalog, pg_temp
-- A monitor never waits behind a lock, and reading a finding can.
SET lock_timeout = '1s'
AS $$
  WITH f AS (
    SELECT * FROM @extschema@.limit_runway_findings(min_used)
    -- A gap is not something to act on, so not established is not returned (docs/act.md).
    WHERE state <> 'not established'
  ), r AS (
    SELECT f.rank_class, f.kind, f.object, f.until_date, f.used_fraction,
           c.tier, c.command, c.note
      FROM f
      CROSS JOIN LATERAL @extschema@.limit_runway_command_row(
                    f.rank_class, f.kind, f.object, f.until_date, f.from_date, f.used_fraction,
                    f.limit_value) c
     -- Belt and braces with the derivation's own guard: no row without a statement.
     WHERE c.command IS NOT NULL
  )
  SELECT r.tier, r.kind, r.object, r.command, r.note
    FROM r
   ORDER BY r.rank_class, r.until_date NULLS LAST, r.used_fraction DESC NULLS LAST, r.object
$$;

COMMENT ON FUNCTION @extschema@.limit_runway_command(numeric) IS
  'One runnable statement per finding, the least destructive that can work, with its tier (plan, '
  'schedule or act) and its cost in the same row: pasting it is the reader''s decision, and this '
  'extension runs nothing. A gap, a finding that is not established, is not returned, and a partition '
  'whose lower bound the finding does not carry produces no row rather than a placeholder. Intended '
  'for psql: SELECT command FROM limit_runway_command() \gexec. Read-only.';

REVOKE EXECUTE ON FUNCTION @extschema@.limit_runway_command_row(integer, text, text, timestamptz, timestamptz, numeric, numeric) FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION @extschema@.limit_runway_command(numeric) FROM PUBLIC;
