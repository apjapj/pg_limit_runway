# pg_limit_runway changelog

## 0.10.0 (2026-12-31)

0.9.1 was not released on its own: its fixes (below) ship in this release, and a server on the
published 0.9.0 updates straight to 0.10.0 (`ALTER EXTENSION pg_limit_runway UPDATE`, which runs the
0.9.0 -> 0.9.1 and 0.9.1 -> 0.10.0 scripts in turn). Four more hard limits, each measured on
PostgreSQL 14 to 19 before it was written, a time budget for slow servers, and a fixed order. The
0.9.1 -> 0.10.0 step adds four open helpers and replaces `limit_runway_keys()`,
`limit_runway_findings()`, `limit_runway_text()`, both samplers, `limit_runway_command_row()` and the
view in place, so every grant stays. No table or row type changes.

- **`lock table`**, object `server`: the shared lock table. Full, any session that needs one more lock
  fails with "out of shared memory", and so does every new connection, so nothing can check it at
  that moment. `limit_runway_sample_connections()` records it every minute and the finding is the peak
  over `limit_runway.peak_window`, as for connections, naming the process that holds the most. The
  size follows each major's formula; 14 to 18 can grow past it into spare shared memory (class 1
  "past its size"), 19 cannot ("full"). The command doubles `max_locks_per_transaction`. Scenario s28.
- **`notify queue`**, object `server`: the `NOTIFY` queue, full at which every transaction that sent a
  `NOTIFY` fails at `COMMIT`. A peak, the same way. It names a listener blocked writing to a client
  that does not read as the holder, and sessions idle in a transaction as candidates; no view shows
  which sessions listen. No command. Scenario s29.
- **`toast values`**, object the table: an estimate of the values stored out of line against the
  4,294,950,912 IDs a TOAST table can hold, from its `reltuples` and a sample of 100 blocks (ten runs of ten) where
  the role may read it, or the chunk count, the most there can be. `read_via` starts with `estimate:`
  and says which. Sampled hourly from the usual threshold for a date. No command. Scenario s30.
- **`columns`**, object the table: attribute numbers used against 1600, dropped columns included, from
  `pg_class.relnatts`. Catalog only. No command. Scenario s31.

None of the four takes a lock on a table except the TOAST sample, which takes `ACCESS SHARE` on the
TOAST table under the 1-second lock timeout and gives it back at once.

**A time budget.** On a busy server with 20,000 tables, slow disks during checkpoints made 2 of 18
daily checks outrun their 30 s `statement_timeout`, and the timeout cancelled the whole answer. The
optional per-relation reads (file sizes, behind-the-data reads, key reads and TOAST samples) now stop
at `limit_runway.time_budget`, an interval, default 20 s, or two thirds of `statement_timeout` where
that is less, counted from the start of the statement. What was left is one `not established` row per
kind (`relations not sized`, `sequences not read against their data`, `keys not read`, `TOAST tables
not sampled`), naming the setting; sequence limits, wraparound, connections and the server-wide
counts are never skipped. A value that is not an interval falls back to 20 s and is named. New helper
`limit_runway_time_budget()`. Test 15, defect `time-budget-ignored`.

**The same findings always come in the same order.** The view and `limit_runway_text()` ordered by
class, date, share used and object, so two rows with the same object (a database's XID and MultiXact
ages, or the server's lock table and NOTIFY queue) came in whatever order the plan gave, and on PG 19
`limit_runway_text()` returned its rows in another order after a major upgrade. Kind and then detail
now break the last ties.

## 0.9.1 (not released on its own: ships in 0.10.0)

Two faults in 0.9.0's key check: a failure on large catalogs and a false alarm. The 0.9.0 -> 0.9.1
update recreates only the helper
`limit_runway_keys()`; `limit_runway_findings()`, `limit_runway_unwatched()` and `limit_runway_sample()`
are replaced in place and keep their grants.

**Keys that are no counter are no longer findings.** 0.9.0 read every integer column of a primary key
or unique index with no sequence as a counter the application numbers, and reported it once its
highest value passed half its type's maximum. A daily check on PostgreSQL 18 with the family installed
found `query_regress_history.queryid` reported near the `bigint` limit, and alerted on at level 4: a
pg_stat_statements `queryid` is a hash, so its highest value sits anywhere in the range from the first
rows. Two kinds of key column are now not read as counters:

- a later column of a composite key (here `queryid` in `(sampled_at, dbid, queryid, toplevel)`, or `id`
  in `(tenant_id, id)`): the key is the combination, so the column need not rise at all. This also drops
  0.9.0's `not checked` rows for such columns, which no index leads with. An id numbered this way is
  not watched, and `limit_runway_unwatched()` says so.
- a key column whose values are spread like a hash, random or time-based number: the three gaps between
  its four highest distinct values all exceed 10 and are not all equal, and the table holds under one
  row per thousand values between its lowest and highest (or has never been counted). Here
  `queryid` leading `(queryid, toplevel)`. Each value is one index descent, so a leading column that
  repeats costs no more than a unique one.

The leading column of a composite key is still read, so a partitioned table's application-numbered
`id` in `(id, created_at)`, which must include the partition key, is still dated.

Neither is a finding or sampled; `limit_runway_unwatched()` lists each with the reason, so it is not
silently passed over. A counter, however close to its limit, is still reported: its highest values lie
close together, or step evenly, or its rows fill much of its range; one imported row far above the rest
leaves gaps of 1 below it and still counts. `limit_runway_keys()` gains a column, `not_counter`, with
the reason. `int4` keys were affected the same way and are covered by the same rules. Known limit: a
key with fewer than four distinct values cannot be told apart and is still read as a counter.
Scenario s26; defects `composite-key-counted` and `hash-key-counted`.

**A large catalog no longer makes the whole answer fail.** 0.9.0 read every key in one transaction and
kept each table's lock to its end. On a server with 20,000 tables and the default
`max_locks_per_transaction` (64), `limit_runway_findings()` and `limit_runway_text()` failed with "out of
shared memory" at a peak of 14,813 locks held by the one call (PostgreSQL 18), so every kind was lost,
wraparound and sequences included, and other sessions could find the lock table full meanwhile. Now:

- each read runs in a block rolled back once its values are in hand, so its locks go at once. The key,
  sequence, behind-the-data, DEFAULT-partition and relation-size readers all do this, in
  `limit_runway_findings()` and `limit_runway_sample()`.
- the partition check and the check for a `nextval()` DEFAULT deparsed each bound or DEFAULT with
  `pg_get_expr(expr, relation)`, which opens that relation and keeps its lock to the end of the call: one
  lock per partition, or per table with a DEFAULT. They now deparse with no relation, as neither names a
  column (a generated column's expression is skipped).
- the same 20,000 tables plus a table of 2,000 partitions: the call answers with a peak of 49 locks, none
  of them on a user table between reads.
- a key whose one read would lock more relations at once than a tenth of the server's lock table (at
  least `max_locks_per_transaction`), counting a partitioned table's partitions and every index, is not
  read, and is a `not checked` row with the count (the 2,000-partition table above: 4,002 relations
  against a budget of 640).
- at most `limit_runway.key_reads` keys (default 1000) are read per call, riskiest first: keys already
  sampled, then `int2`, `int4`, `int8`, the tables with most rows first. The rest are one
  not-established row, `keys not read`, with how many and the setting, not one row each;
  `limit_runway_unwatched()` lists them by name.
- should the key reads fail anyway (the lock table filled by other sessions), that is one
  not-established row, and every other kind is still reported.

Scenario s27 (20,000 tables, peak locks measured from a second session); test 12; defect `locks-kept`.

**A large catalog no longer takes minutes.** The first 0.9.1 build passed the lock check above, but on
the daily check's busy catalog (20 schemas of 1,000 tables, each with a `text` column, a primary key
and a second index, never analyzed, pgbench running; 120,000 `pg_class` rows) `limit_runway_findings()`
and `limit_runway_text()` were cancelled by the check's 30 s `statement_timeout`. Measured on PostgreSQL
17: findings 453 s, text 380 s, notify 349 s, command 348 s. The relation-size reader looked up, for
every candidate, the table a TOAST table belongs to; `pg_class` has no index on `reltoastrelid`, so each
lookup read all of `pg_class`, and every never-analyzed table and its TOAST table is a candidate: 40,000
lookups of 120,000 rows. The owner of a TOAST table and the table of an index are now looked up only
for a relation that is reported. Two smaller costs on the same catalog: the behind-the-data read of each
sequence is one statement instead of two, and the key reader applies its filters before it walks
partitions and deparses DEFAULTs. That gave findings 21 s under load, still too close to 30 s on a
slower server, so the rest of the time was cut too:

- file sizes are read in batches, one statement for up to a quarter of the lock budget (500 at most),
  rolled back once read so the locks go, through a new internal helper,
  `limit_runway_relation_sizes(oid[])`. So are the sequences' `last_value` and `is_called`.
- a never-analyzed TOAST table whose table is 0 bytes is not read: with no rows nothing points into it.
- whether a sequence is behind its data is not read for a never-analyzed table of 0 bytes, and is read
  for at most `limit_runway.data_reads` sequences per call (default 5000). The rest are one
  not-established row, `sequences not read against their data`; their own limits are reported as usual.
- the key reader keeps key columns as numbers until the end and filters before it deparses a DEFAULT,
  where the planner had deparsed every serial column's DEFAULT first.
- JIT is off in the functions that read the catalog: its compile of their large catalog queries took
  0.6 s each, longer than running them.

The same catalog on PostgreSQL 17 with pgbench running, on a 4-core host already at load 8: findings,
text, notify, command and sample 7 to 9 s each, the lock peak 179; findings about 4 s with no load
of our own. A relation near 2^32 blocks is still found: every relation whose `relpages` reach 1% of the
limit, or that has never been vacuumed or analyzed, is still measured, except a TOAST table of an empty
table. Scenario s27 now gives its 20,000 tables a `text` column and a second index and
runs every reader under a 30 s `statement_timeout`; it had no TOAST tables and no time limit, which is
why it passed. Test 13 counts the `pg_class` rows each reader scans, which wall time on a shared runner
cannot show reliably; defect `catalog-scan`.

## 0.9.0 (2026-12-31)

No date from too little history, and four new kinds of limit. The 0.8.0 -> 0.9.0 update drops and
recreates `limit_runway_findings()`, the `limit_runway` view and `limit_runway_text()`, so grants on
them must be re-issued; the update prints each one as a `WARNING`.

**No date until the samples cover a day.** 0.8.0 gave a projected date from any two samples. In a lab,
two samples taken two seconds apart dated a limit "tomorrow", and the alerts ranked it as under a day.
A slope now gives a date only when its two samples are at least `limit_runway.min_span` apart, default
`1 day`. Until then the finding is `no rate yet`, ranked and alerted by the share of the limit used,
and its detail says how much history there is and when the first date can come. The rule lives in one
place, `limit_runway_min_span()`, and every path that gives a date reads it: the findings, the view,
the text, `limit_runway_notify()`, the commands' tiers and `limit_runway_rate()`, whose `rate_source`
is the new value `too short` meanwhile. The 24-hour slope is held to the same minimum, so with the
default it needs a sample about a day old, which an hourly schedule has. A bad value falls back to the
default and says so; `0` restores the 0.8.0 behaviour. Scenario s23.

**Three new columns** on `limit_runway_findings()` and the view, after `from_date`: `rate_span`, the
time the samples behind a projected date cover; `observed_at`, when `current_value` was read (the
sample's time for a connection peak); `read_via`, how a value that needs a table read was read
(`index <name>`, `file size`, `not read`), otherwise NULL.

**Keys the application numbers** (kind `key`, object `schema.table.column`). Integer primary-key and
unique columns with no sequence were only listed by `limit_runway_unwatched()`. Their highest value is
now read through the end of a valid btree index that leads with the column, one leaf page, and
reported by the sequence rules, with dates once sampled. A key with no such index (the second column
of a composite key, say) or that the role cannot read gets a `not established` row of its own whose
detail starts `not checked:`, so it is never left out. `limit_runway_unwatched()` keeps its row type and
now lists only those keys; partitions are no longer listed apart from their parent. Command: `ALTER
TABLE ... TYPE bigint` for `int2`/`int4`, none for `int8`. Scenario s24.

**Relation size** (kind `relation size`, object `schema.relation`). A table, index, materialized view
or TOAST table cannot pass 2^32 - 1 blocks, 32 TB at 8 kB; each partition is checked on its own.
`pg_relation_size()` is called only where `relpages` reaches 1% of the limit or the relation was never
vacuumed or analyzed. No command.

**Server-wide counts** (kinds `replication slots`, `wal senders`, `prepared transactions`, object
`server`). Against `max_replication_slots`, `max_wal_senders` and `max_prepared_transactions`; class 1
`full`, else class 4 `in use` from `min_used`; no row when a setting is 0. The plural kind keeps the
slot count apart from the per-slot `replication slot` rows. Command: `ALTER SYSTEM SET` to double the
setting, with the restart and standby requirements in the note. Scenario s25.

**Sampler.** `limit_runway_sample()` records keys and relation sizes from `limit_runway.sample_min_used`
(default 10%) or once already sampled, as it does sequences, and returns a row for each.

**For readers.** Existing kinds, object names and columns are unchanged; the new columns are appended.
pg_config_risk reads `limit_runway_rate()`, which keeps its row type and grant; its xid date waits for
a day of samples like every other. pg_connection_cause reads connection rows by name and is unaffected.
The abstract is now "Which hard limit will we hit next, and when?".

## 0.8.0 (2026-12-29)

Connection headroom as a peak, and a date for idle slots on PostgreSQL 18 and later. The 0.7.3 ->
0.8.0 update path replaces the bodies of `limit_runway_findings()` and `limit_runway_sequences()` and
adds one function; no row type,
view or existing grant changes.

**Connection peaks.** New `limit_runway_sample_connections()`, meant to run every minute, records the
client connection count for the server and for every role and database with a connection limit in
`limit_runway_history` (kind `connections`). It writes a row only for a new high in the clock hour,
the first sample of the hour, or a changed limit, so a quiet hour costs one row per limit.
`limit_runway_findings()` then reports, for each connection limit, the highest count over
`limit_runway.peak_window` (default 7 days) with `state = 'peak'`, the share against today's limit
(capped at 100%), when the peak was, and the count now. An hourly sample misses a five-minute storm,
which is why this is a separate, light sampler: it reads `pg_stat_activity` and the limits only.
Without samples the row is the count now with `state = 'current, not a peak'`, as before, and its
`then` says how to get a peak. A limit that is full now is still class 1 with the same detail.
A `limit_runway.peak_window` that is not a positive interval falls back to 7 days and says so in
each connection row's `then`, rather than failing the whole call. The sampler needs `pg_read_all_stats`; without it, it records nothing and returns
`not_established = 1` rather than a low peak. It is closed to `PUBLIC` like `limit_runway_sample()`.

**Idle slots (PostgreSQL 18 and later).** With `idle_replication_slot_timeout` set, an inactive slot
that reserves WAL gets the date the timeout invalidates it, `inactive_since` plus the timeout, as a
class 2 date. It applies to physical and logical slots alike and not to synced standby slots, as the
PostgreSQL 18 documentation says. Past that date the slot is class 1, "about to be invalidated",
because the next checkpoint invalidates it. A slot with `max_slot_wal_keep_size` set takes the sooner
of the two dates; one without it, which 0.7.3 reported as "not established", now has the timeout's
date. Measured on 18.7 and 19.0: an idle-timeout invalidation reads `wal_status = 'lost'`, which was
already reported as invalidated; on 17 and later the row now names its `invalidation_reason`.

**Compatibility for readers of `limit_runway_findings()`.** Columns and kinds are unchanged. A
connection row's `current_value` and `used_fraction` are the peak once samples exist, not the count
now, and its `state` can be the new value `peak`. `state = 'peak'` is the one marker: every
connection row whose `current_value` is a peak carries it, and `full` and `current, not a peak` carry
the count now, so a role full now reads as `full` with today's count even after a higher peak. A slot row's `state` can be `date`. pg_config_risk
and pg_connection_cause do not read connection or slot rows today.

**Cost with many sequences.** `limit_runway_sequences()`, which `limit_runway_findings()` and
`limit_runway_sample()` both call, looked for a `DEFAULT nextval()` column for every sequence by
deparsing every column default in the database, though it reads the result only for a sequence no
column owns. With 2000 serial tables that was four million `pg_get_expr()` calls: one call of
`limit_runway_findings()` took about 30 s on a shared 4-CPU host (about 15 s in the audit). The lookup
now runs only for an unowned sequence; the same fixture takes under 1 s, and the findings are
byte-identical (md5 over every non-connection row, PostgreSQL 18). The update script replaces the
function's body with `CREATE OR REPLACE`.

**Pinned search_path.** Every function now runs with `search_path = pg_catalog, pg_temp`, so a caller
(or a sibling extension calling in) whose `search_path` puts a writable schema ahead of `pg_catalog`
cannot shadow a function the bodies call. Under ordinary settings 0.7.3 was not exploitable; this
closes the case where the caller's path is hostile. The update script sets it on every function, by
`CREATE OR REPLACE` for the three replaced and `ALTER FUNCTION ... SET` for the rest, which changes no
body or grant. One visible effect: a DEFAULT partition named in a partition finding is always
schema-qualified now. `test/09_search_path.sql` checks the setting on every function and calls the
readers and samplers with `now()` and `statement_timestamp()` shadowed.

**Public tree.** The replication topology job's scripts (`ci/replication*.sh`,
`ci/replication-standby.sql` and the topology runner script) run on the internal forge only and are left
out of the public commit and the archive. Comments no longer name the maintainer outside the
published maintainer field. The release kit is re-vendored from the shared one, whose public-release
check now also looks for host, tool and personal names; the older copy here did not, which is why
0.7.3 shipped them.

**Repository.** The Dependabot configuration no longer names a reviewer account.

## 0.7.3

First PGXN release. It adds one optional PostgreSQL 19 finding and the public-tree cleanup. The
0.7.2 -> 0.7.3 update path is one `CREATE OR REPLACE FUNCTION`; no row type, view or grant changes.

**PostgreSQL 19 lock statistics.** `limit_runway_findings()` reads `pg_stat_lock` only on 19 or
later and adds a `locks` / `server` finding with `state = 'fast-path overflow'`, `rank_class = 4` and
label `observed pressure` when `fastpath_exceeded` is non-zero since `stats_reset`. The detail names
`max_locks_per_transaction` as the lever and carries `waits` and `wait_time` as context.
`limit_runway_text()` renders it; it has no automatic command and does not notify. PostgreSQL 14 to
18 never read the view and their findings are unchanged.

**Update path.** `pg_limit_runway--0.7.2--0.7.3.sql` replaces the body of `limit_runway_findings()`;
`CREATE OR REPLACE` keeps the existing grants. The release script is `pg_limit_runway--0.7.3.sql`.
Existing 0.7.2 installations update without a row type or grant change.

**Public tree.** The tree no longer names the private runner host, the private harness, the private
image pipeline, or the internal topology repository. CI runner labels and image locations come from
repository variables. PostgreSQL 19.0 replaces the 19rc1 pre-release in the CI and local matrices,
and the release route builds and checks a PGXN archive without publishing it. The archive keeps the
executable bit on scripts, and the route accepts a release tag that already exists on the internal
remote when it points at the commit being released.

**Documentation.** INSTALL.md documents the alerter grants for `limit_runway_notify()` and
`limit_runway_notify_resolved()` (the two senders, `limit_runway_findings()`,
`limit_runway_urgency()` and the `limit_runway_alert` privileges), the `limit_runway_command_row()` and
`limit_runway_urgency()` grants a monitoring role needs to call `limit_runway_command()`, and the
`SELECT` a prune-only role needs beside `DELETE` on the history. The security and conduct files use
project-domain contact addresses.

**Tests.** `test/07_lock_stats.sql` forces a 200-relation fast-path overflow on 19 and proves the
finding, the no-command contract and the reset; on 14 to 18 it proves no lock row.
`test/05_upgrade.sql` checks that the 0.7.2 to 0.7.3 update installs the new function body.

## 0.7.2 (2026-10-28)

The release and tag now agree. 0.7.1 was tagged while the control file still said `0.7.0`, so
`CREATE EXTENSION` from that tag installed 0.7.0. The new tag is 0.7.2, the control says 0.7.2, and
the release and update scripts carry the new version.

**No SQL over 0.7.0.** Every database object is byte-identical to 0.7.0. The release script is
`pg_limit_runway--0.7.2.sql`; the empty update paths are 0.7.0 to 0.7.2 and 0.7.1 to 0.7.2. The
script route and its marker move to 0.7.2. Existing 0.7.0 or 0.7.1 installations update without a
row type or grant change.

## 0.7.0 (2026-10-21)

`limit_runway_rate(kind, object)` exposes the projection's two slopes: samples, epoch, segment start,
newest observation, the 7-day and 24-hour rates, `rate_source` (`none`, `7-day`, `24-hour`, `both`,
`disagree` or `flat`), the factor-of-two `disagree` flag, both projected dates and the date the
finding uses. It makes the 7-day versus 24-hour disagreement visible without changing
`limit_runway_findings()`'s row type.

Additive: one function and its `COMMENT`, with a 0.6.0 -> 0.7.0 path. No new history, sample or
configuration.

## 0.6.0 (2026-10-21)

Keys with no sequence are listed instead of skipped. `limit_runway_unwatched()` reports every
integer primary-key and unique-index column that has neither an owned sequence nor a `nextval()`
default, with its table, column, key kind and the reason. Before this, such a column was invisible:
a reader could not tell an application-generated key from a column with nothing to watch.

Catalog only: no table is scanned, and there is no new sample or history row. Serial, identity,
`OWNED BY` and `DEFAULT nextval()` columns are excluded because `limit_runway_sequences()` already
watches their sequence; included columns of a covering unique index are not key columns and are not
listed. The function is closed like the other readers and is additive, so the update path is one
`CREATE FUNCTION` and no existing object changes.

## 0.5.2 (2026-10-21)

Composite foreign keys are read. A multi-column constraint whose `int4` child column references a
`bigint` parent column produced no finding, and no note saying it had been skipped.

`limit_runway_findings()` and `limit_runway_sample()` joined `conkey[1]` to `confkey[1]` and filtered
`cardinality(conkey) = 1`, so every composite key was invisible. Both now unnest `conkey` with
`confkey` and examine each pair: an `int4` child column against a `bigint` parent is a finding, and
an `int4`-to-`int4` pair in the same key is not. A composite key with two qualifying pairs yields
two findings, one per child column, because each column has its own limit.

No signature or returned-column change, so both functions are replaced with `CREATE OR REPLACE` and
existing grants survive. The sampler is changed with the finder, so a composite pair is recorded in
the history as well as reported live, and a series starts from the first sample after the update.

`scenarios/s20_composite_fk.sh` builds the shape: the parent sequence is under 0.001% used, the
child insert fails with `integer out of range`, and the Act stage's
`ALTER TABLE ... ALTER COLUMN ... TYPE bigint` makes the same insert succeed. Against 0.5.1 the
scenario fails twice (no finding, and the insert after an empty command), which is the check that it
tests the change rather than the fixture. Evidence is committed for PostgreSQL 14 to 19.

# changelog

Versions are listed newest first. Released tags are never edited: a change that needs
a new entry gets a new version.

## 0.5.1 (2026-10-19)

A patch release for one defect found by the family's works-alongside test.

`limit_runway_sequences()` required `SELECT` on a sequence but not `USAGE` on the sequence's
schema. A role can hold the first without the second; the read then raised "permission denied for
schema", which took the whole function down instead of marking that row unreadable. Reproduced
with `cron.jobid_seq`, which exists once `pg_lock_tree`'s `pg_cron` test has run in the same
database. The function now requires both privileges before it reads.

No signature, returned column or table changes; `CREATE OR REPLACE` in the update path.

## 0.5.0 (2026-10-19)

The two escalation keys of the shared `pg_incident_watch` alert contract, on the event the
contract expects them on.

**Behaviour change: an escalation is now an `alerting` event with `previous_level` set. This
release stops sending `escalated`, which the contract reserves and says no tool sends. A listener
that branched on `escalated` must branch on `previous_level` instead; a listener that ignored
`escalated` sees no change beyond the two new keys.**

- `limit_runway_notify()` sends `event = 'alerting'` for an escalation as well as for an onset,
  and adds `level` and `previous_level`. `level` is the count read after the increment: 1 at
  onset, prior + 1 at each escalation. `previous_level` is null at onset and the previous level
  after that. `escalated` is reserved by the contract and sent by no tool; this release stops
  sending it, and no value is removed from the vocabulary.
- `limit_runway_notify_resolved()` adds `level` to the `cleared` payload: the last level the
  incident reached. `previous_level` is absent there, not present and null.
- No signature, returned column or table changes. Both functions are replaced, so grants and
  comments survive. The update path from 0.4.1 ships.

This matches `pg_lock_tree` 1.2.0 and `pg_bloat_cause` 0.4.0, and completes the family: all
three tools now send the escalation keys on `alerting`.

## 0.4.1 (2026-10-15)

A quoting fix to the Act stage, and the first test that runs an update path.

`limit_runway_command_row()` split the finding's `object` on `.` and then applied `%I` to each part, but
the finder builds that object with `%I` already, so any name that needed quoting came back
double-quoted: `"lr C"."Mixed Table".id` became `"""lr C"""."""Mixed Table""".id`, a statement naming an
object that does not exist, which is the first rule of [docs/act.md](docs/act.md) broken. A lowercase
name was unaffected, which is why every 0.4.0 fixture passed. The derivation now recovers the names
with `parse_ident()`, which also splits a dot inside a quoted name correctly, and quotes each exactly
once; a new partition's name is one quoted identifier with the date suffix inside the quotes, so a
mixed-case parent gives `"Events Tbl_20260301"` and not `"Events Tbl"_20260301`. The `xid` and
`multixact` notes gained one clause: `VACUUM` cannot run inside a transaction block.

- **No re-grant needed.** The function's row type does not change, so this update path is a single
  `CREATE OR REPLACE FUNCTION` body plus its comment and `REVOKE`: no `DROP`, and no grant taken with
  it. 0.4.0's drop-and-recreate of the findings function stays as it is; an installation still at
  0.3.0 runs both update scripts in order and the 0.4.0 re-grant note below still applies to it.
- `test/05_upgrade.sql` is new, and is the first thing in the repository to execute a
  `pg_limit_runway--X--Y.sql` at all: it creates 0.3.0, updates through the chain, and asserts the
  changelog's promises, including that a monitor role's grant is gone until it is re-issued. It drops
  the extension before it creates 0.3.0, so it runs whether or not the server already carries one:
  the Forgejo scenario jobs install 0.4.1 before `pg_prove`, and a bare `CREATE EXTENSION ... VERSION
  '0.3.0'` refused it as already existing, a red run `ci/job.sh` (which does not pre-install) could
  not reproduce.
- `test/04_command.sql` grows a quoted schema and one quoted fixture of each kind the command builds
  by splitting the object, plus an order assertion, a note assertion and a 0.5-set parity assertion.
- The scenario s4 now prints the command the Act stage builds for its foreign key, so the statement
  itself is under the byte-identical evidence check.
- `pg_limit_runway--0.4.0--0.4.1.sql` opens with the `\echo Use "ALTER EXTENSION ..." \quit` guard
  every other release and update script carries, so sourcing it in psql aborts with the instruction
  rather than failing later on `@extschema@`.
- `SECURITY.md`'s supported-versions table had named 0.2.1 as the current release since 0.2.1; it
  now names 0.4.1, and `scripts/lint-docs.sh` checks a "current release" table row against the
  control file's `default_version`.
- Documents that called the tested range "14 and 18" now state the range CI actually runs, 14 to
  18, and `scripts/check-pg-versions.sh` (run by `make lint`) fails if the matrix skips a version
  inside its range, if another workflow runs a version the matrix does not, or if a scenario has no
  committed evidence for a matrix version. Both CI lint jobs now run `make lint`, so a check added
  to the Makefile cannot be missing from CI: two were.
- `CONTRIBUTING.md` records the convention the remaining "measured on 14 and 18" sentences follow: a
  past measurement names the versions it was measured on and is left as written, while a coverage
  claim names the matrix range, 14 to 19. Its own test list also had a stale count, `test/04_command.sql`
  as `plan(42)` against the `plan(43)` it now is.
- `defects/` records the extension's real defects and `make defects` re-injects each one and requires
  the test that caught it to fail, so the 0.4.0 quoting bug cannot come back unnoticed: the record is
  the reverse of the 0.4.1 fix, and `test/04` must fail while it is applied. It reports a regression
  rate, not a one-time check.
- `ci/job.sh` gained a preflight that names a missing docker CLI or an unanswered daemon before the
  build, where that failure was previously "failed to connect to the docker API".
- `scripts/lint-docs.sh` checks the test list now, the way it already checks the scenario count: every
  `test/*.sql` must be named in `CONTRIBUTING.md` and its `plan(N)` must match the file, so the stale
  count above cannot come back.

## 0.4.0 (2026-10-15)

The Act stage: for every finding that needs action, the least destructive statement that can work, with
its tier and its cost. `limit_runway_command()` returns one runnable row per finding, for pasting or for
`SELECT command FROM limit_runway_command() \gexec`; it runs nothing itself. The tier is the coarser
grouping of the same ladder the sender uses: `plan` more than 7 days out, `schedule` 1 to 7, `act` under
a day or failing now. A finding the tool cannot establish is not returned, because a gap is not
something to act on. The statement and the note for each kind are the contract in
[docs/act.md](docs/act.md); the row shape and the three tiers are in [docs/command.md](docs/command.md).

One existing object changes, additively but not in place. A partition finding now carries `from_date`,
the last partition's lower bound, so `limit_runway_command()` can build the next
`CREATE TABLE ... PARTITION OF` with an exact width instead of a placeholder. A `RETURNS TABLE`
function's row type is part of its signature, so the update drops and recreates
`limit_runway_findings()`, and with it the `limit_runway` view and `limit_runway_text()`, which depend
on it.

- **Re-grant after the update.** Dropping the view and `limit_runway_text()` drops their grants too. A
  role that had `GRANT SELECT ON limit_runway` or `GRANT EXECUTE ON FUNCTION limit_runway_text(...)`
  needs them re-issued (INSTALL.md lists the monitoring grants). The extension's own rule, that nothing
  is executable by `PUBLIC`, is restored by the update.
- `limit_runway_command()` is closed by default, like the other readers: grant it to the role that
  should run the statements.
- `limit_runway_findings()` grows one column, `from_date`, and the `limit_runway` view grows it too,
  appended after `unknowns` so every earlier column keeps its place.

Internal: `limit_runway_command_row()` holds the per-finding derivation, so the statement for a kind a
test cannot build inside one transaction (an xid age, a lost replication slot) is still pinned with a
synthetic row. It is `REVOKE`d from `PUBLIC`.

## 0.3.0 (2026-10-15)

The Detect stage: it tells you before a limit is reached, and it stops telling you when there is
nothing to say. `limit_runway_notify()` raises one `NOTIFY` when a limit crosses into the 30-day
window and one more on each halving of it, 15, 7, 3 and 1 days, and nothing in between. Escalation
compares against the urgency at the **last notification**, not against the previous sample: a date
only ever gets closer, so a sample-by-sample comparison would fire on every sample, which is the
failure the state table exists to prevent. `limit_runway_notify_resolved()` raises `cleared` once and
forgets the subject, so the same limit approaching again alerts from the start rather than against a
high-water mark from a problem already fixed. State lives in `limit_runway_alert`; the ladder lives in
`limit_runway_urgency()`, a pure function so the sender and the resolver read it the same way. A
finding the tool cannot establish never notifies: a gap in coverage is not an event. The design,
including why the ladder is five geometric edges rather than three, is in
[docs/command.md](docs/command.md). No existing object changes, so the update path is additive.

`limit_runway_command()`, the Act stage, is not here. It is next.

## 0.2.2 (2026-10-14)

A correction with a consequence. A sequence that a column fills by `DEFAULT` and not by
`OWNED BY` has no `pg_depend` row, so this extension could not read the column, and it
reported the sequence's own `MAXVALUE` as the effective limit. For an `int4` column beside a
`bigint` sequence that number is too permissive: the column runs out at 2147483647 and the
sequence's ceiling is far above it, so the finding said there was room the next insert did
not have.

- `limit_runway_sequences()` returns two new columns, `dflt_object` and `dflt_coltype`: the
  column whose `DEFAULT` calls `nextval()` on this sequence, and its type, populated only
  when no dependency ties the two together.
- `limit_runway_findings()` adds an unknown for that shape, naming the column and the fix:
  `ALTER SEQUENCE ... OWNED BY ...`.
- The update path drops and recreates `limit_runway_sequences()`, because a `RETURNS TABLE`
  function's row type is part of its signature and cannot be changed by `CREATE OR REPLACE`.

## 0.2.1 (2026-10-12)

**No SQL changed over 0.2.** The tag exists so the tag matches the tree: 0.2.1 carries a
corrected status line in the README, the doc-facts lint, and a scenario installer that
lists every release and update script rather than a chosen subset.

- `scenarios/install-extension.sh` gained the 0.2.1 release script. Without it the
  GitHub scenario job installed 0.2.1's extension directory and found no file for the
  new `default_version`, and reported the extension as not installed on the server. The
  lint now fails if any release, update or control file is on disk, in `DATA`, and
  absent from that explicit list.
- README: the status line said 0.1 with no dates and not tagged while step 5 said 0.2
  was done. Corrected, and a lint rule now fails when a document claims an untagged or
  unreleased extension while a tag exists.

Upgrading: `ALTER EXTENSION pg_limit_runway UPDATE TO '0.2.1';` from 0.2. A no-op SQL
path.

## 0.2 (2026-10-11, tag v0.2.0)

The first release. Adds history, and with it the projected dates that are the point of
the tool.

- `limit_runway_sample()` appends one row per limit per sample, on the caller's rights,
  scheduled hourly. It is the only writer.
- `limit_runway_history` holds the samples, one epoch per series.
- `limit_runway_prune()` forgets samples older than 35 days.
- A date appears wherever two samples in one unbroken series show real movement. One
  sample reports "no rate yet"; a series that has not moved reports "not moving".
  Neither is a date.
- A new epoch starts whenever the position falls or the limit changes, so a restore, a
  cycling sequence's wrap and a raised `MAXVALUE` each break the series rather than
  being fitted across. Where the 7-day and 24-hour rates disagree by more than a factor
  of two, both dates are reported, ranked by the sooner.
- Sequences are sampled from `limit_runway.sample_min_used` (10% by default) used, and
  a sequence already sampled is always sampled again so its series never loses its
  start. A limit the scheduling role cannot read is reported as not established, never
  as a zero that reads as fine.

Upgrading: `ALTER EXTENSION pg_limit_runway UPDATE TO '0.2';` from 0.1.

How rates are measured: [docs/rate.md](docs/rate.md). How 0.2 implements them, and
what it still does not know: [docs/history.md](docs/history.md). How findings are
ordered: [docs/ranking.md](docs/ranking.md).

## 0.1

Current state only: every hard limit the server can see, with no history and no dates.
**Never tagged**, so there is no public 0.1 to install from. The 0.1 release script and
the 0.1 to 0.2 update path ship, because an installation built from a pre-0.2 checkout
still needs a path forward.