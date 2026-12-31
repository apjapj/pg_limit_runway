# rate: how "runs out on" is measured, and when it is not a rate at all

**For: whoever writes the sampler and the projection, and whoever has to trust a date it prints.**
pg_limit_runway's headline is a date: "`orders.id` (int4) runs out on 14 March at the current rate".
This document settles what "the current rate" means before any SQL. Every figure links to the scenario
evidence it comes from, and `scenarios/check-evidence.sh` fails if one does not.

## A date needs two observations

A rate is a slope, and one sample is a point. With one sample the tool reports the current value and the
limit and says **no rate yet**; it never invents a date. This holds for every limit below that has a rate.

The slope is taken over the **last 7 days** of samples, with the **last 24 hours** shown beside it, so a
recent acceleration is visible rather than averaged away. Where the two disagree by more than a factor
of two, the finding says so instead of picking one.

### A date needs a day of samples (0.9.0)

Two samples are enough for a slope, and not for a date. In 0.8.0 two samples a couple of seconds apart
gave a projected date, and a fast-moving pair dated a limit "tomorrow", which the alerts ranked as under
a day. Since 0.9.0 a slope gives a date only when the two samples it is drawn between are at least
`limit_runway.min_span` apart, default `1 day`; the 24-hour slope is held to the same rule as the 7-day
one, so with the default it needs a sample about a day old, which an hourly schedule always has. Until
then the finding is "no rate yet", ranked and alerted by the share of the limit used like any finding
without a date, and its detail says how much history there is and when the first date can come: the
oldest sample of the series plus the minimum. `limit_runway_rate()` says `too short` meanwhile and gives
no date. Every path reads the same rule from `limit_runway_min_span()`: the findings, the view, the
text, the alerts, the commands' tiers and `limit_runway_rate()`. A projected date carries the time its
samples span in `rate_span`. A value that is not an interval of zero or more falls back to the default
and every dated row says so; `0` gives back the 0.8.0 behaviour. Scenario s23 is the case that found it.

## Per limit: what is sampled, and what the scenarios found

**Sequences and identity columns** (s1 to s4, s12, s13). Sampled: `last_value` and `is_called`, read
from the sequence itself, since `pg_sequences` hides the position until the first call and so misses
`setval(..., false)`. Rate: calls of `nextval()` per day. The limit is the *column's* type, reached through `pg_depend`, not the sequence's (s1: a bigint
sequence feeding an int4 column, at [0.000000](../scenarios/evidence/s1_serial_bigint_seq.pg18.txt)% by the usual check
and already failing), or the sequence's own `MAXVALUE` where that is lower
(s3: [1000](../scenarios/evidence/s3_negative_maxvalue_cycle.pg18.txt) on a bigint column), or `min_value` for a
descending sequence.

**A sequence is tied to a column by `OWNED BY`, and by nothing else. A column `DEFAULT` is not a
link.** This is the one thing in this document that can produce a limit which is too permissive
rather than missing, so it is worth reading twice.

`ALTER SEQUENCE ... OWNED BY table.column`, and the identity column that creates the same dependency
implicitly, are what put a row in `pg_depend` with `deptype` `a` or `i`. That dependency is the only
thing this extension follows. A sequence wired up as a column default and nothing more:

```sql
CREATE SEQUENCE def_seq;                                     -- no OWNED BY
CREATE TABLE def_t (id int4 DEFAULT nextval('def_seq'));     -- a default, not a dependency
ALTER SEQUENCE def_seq MAXVALUE 3000000000;
```

has **no** `pg_depend` row, so there is no column for this extension to read. Measured on 18 with
that fixture: `tbl_name` and `attname` are empty, `coltype` and `colmax` are NULL, and the effective
limit reported is `3000000000`, the sequence's own `MAXVALUE`.

**That number is wrong in the dangerous direction.** The real limit is the `int4` column's
`2147483647`, and the next `INSERT` fails there. A caller reading `3000000000` is told the sequence
has room it does not have. Nothing here is misleading about a sequence with no column at all: with no
column there is nothing for the limit to be. The trap is the sequence that does feed a column, which
is exactly why someone created it, and whose column is invisible to this extension.

So: **if a sequence fills a column, give it `OWNED BY`.** That is also what makes the sequence
dropped with the table, and what lets this extension report the column's limit rather than the
sequence's. One statement, and it is the difference between a projection that can fire and one that
cannot:

```sql
ALTER SEQUENCE def_seq OWNED BY def_t.id;
```

After that the same fixture reports `coltype` `integer`, `colmax` 2147483647, and an effective limit
of 2147483647, the column winning over the sequence's larger `MAXVALUE`, which is the rule at the top
of this section. Measured on 18, three sequences side by side. The `bigserial` on a `bigint` column reported `colmax`
9223372036854775807 and the same effective limit. A `bigint` sequence owned by an `int4` column
reported `colmax` 2147483647 and an effective limit of 2147483647, the column winning over the
sequence's own much larger `MAXVALUE`, which is the rule above. A bare `CREATE SEQUENCE standalone
MAXVALUE 100` reported an empty `coltype` and `colmax` and an effective limit of 100. Two things the scenarios showed that change how the rate is read:
- **a failed insert still consumes a value.** In s1 the sequence stood at
  [2147483648](../scenarios/evidence/s1_serial_bigint_seq.pg18.txt) after the insert that overflowed, past the column's
  maximum, so "values left" was [-1](../scenarios/evidence/s1_serial_bigint_seq.pg18.txt). The rate counts attempts, not
  rows, and a sequence past its column's maximum is reported **exhausted**, never as a negative count;
- **CYCLE has no exhaustion date** (s3): `nextval()` wrapped to [1](../scenarios/evidence/s3_negative_maxvalue_cycle.pg18.txt)
  and the insert collided. A cycling sequence is projected to its wrap, and the finding is "will collide",
  not "will run out";
- **"values left" counts calls, in steps of the increment**, from the value the next call hands out. An
  earlier 0.1 counted the values between the position and the limit, which is right only for an increment
  of 1: s13's descending sequence by 3 stood [2](../scenarios/evidence/s13_descending_cycle_and_step.pg18.txt) above its
  floor and its next call failed. A truth table of 32 shapes (increments 1, -1, 3, -3, cycling or not, at
  the end, one step before it, mid-way, never called), measured by calling `nextval()` on 14 and 18, is now
  a pgTAP test: the count equals the calls that succeed, and "exhausted" means none do.

**State first, then a rate.** Before any projection, a sequence is checked against its data: if keys
already exist where the sequence is heading (`max(id)` at or past the next value for an ascending
sequence, `min(id)` for a descending one), the sequence is *behind the data* (s12, rows loaded with
explicit ids and the sequence never advanced) or, for a cycling sequence, has *cycled into existing keys*
(s3, s13). That is reported as a state with no count and no projection: a subtraction there goes negative
and the usual percentage exceeds 100, and neither is a number the tool may print. One more index lookup
says whether the very next default id is taken, so the finding says "the next insert fails" only when it
does. The fix is named for a sequence that does not cycle (`setval` to the end of the data, which the tool
will not run, being read-only); for a cycling one no `setval` is a fix, since it would wrap straight back
into the same keys, and the finding says so. The end of the data is read through an index whose leading
column is the column (s12's plan used it); a column with no such index is "not established", never
scanned. Otherwise the count, and later the projection, proceed from the position.

**Before the wrap, a cycling sequence keeps its count.** The maintainer's review of 0.1 asked whether a descending
CYCLE sequence's count was the distance past its floor rather than the values remaining, and proposed
giving no cycling sequence a count at all. Measured: s13's descending cycling sequence was given
[4](../scenarios/evidence/s13_descending_cycle_and_step.pg18.txt) values left before the wrap, and exactly that many inserts
then succeeded; every cycling shape in the truth table agreed once the count was in steps. So the count is
true and is kept, phrased "N of M values left before it wraps to X", with the `then:` line that inserts
after the wrap collide with any keys still held. After the wrap there is no count: the state is "cycled into
existing keys". A cycling sequence whose column is narrower than its range fails at the column's limit
before it wraps, and is counted as one that does not cycle.

**The rate counts attempts, which the tool cannot see.** Every insert that fails after `nextval()` still
consumes a value (s1), so a sequence advances faster than rows arrive by an amount no catalog records. The
projected date therefore carries an error band the tool cannot narrow, and the finding says the date is
"at the current rate of consumption, including failed inserts" rather than presenting it as exact.

**Foreign keys narrower than their parent** (s4). The rate is the *parent's* sequence; the limit is the
child column's type. s4's parent was at [2147483648](../scenarios/evidence/s4_widened_parent_fk.pg18.txt) with the usual
check under 0.001%, and the child could no longer reference it.

**A composite foreign key is read pair by pair** (s20). The finder unnests `conkey` with
`confkey`, so each pair is examined on its own: an `int4` child column against a `bigint` parent is
a finding, and an `int4`-to-`int4` pair in the same key is not. 0.5.1 joined `conkey[1]` to
`confkey[1]` and skipped every composite key in silence; s20 fails against it and passes against
0.5.2.

**Transaction IDs** (s5). Sampled: `age(datfrozenxid)` per database and the current xid read with
`pg_snapshot_xmax(pg_current_snapshot())`, which s5 showed assigns nothing, while `pg_current_xact_id()`
assigns one: a sampler built on it consumes what it measures. Rate: xids per day. Distances reported:
to `autovacuum_freeze_max_age` ([200000000](../scenarios/evidence/s5_xid_age.pg18.txt) by default), to
`vacuum_failsafe_age` ([1600000000](../scenarios/evidence/s5_xid_age.pg18.txt)) and to wraparound at
[2147483648](../scenarios/evidence/s5_xid_age.pg18.txt). **A forced vacuum is not a reset:** in s5 the anti-wraparound
vacuum ran on a table with autovacuum off, and froze nothing, because it freezes only rows older than
`vacuum_freeze_min_age`. The age is sampled after a vacuum, never assumed to have fallen.

**MultiXact IDs** (s6). Sampled: `mxid_age(datminmxid)`. Rate: multixacts per day, **measured, never
derived from row counts**: s6 made [100](../scenarios/evidence/s6_multixact.pg18.txt) multixacts from 100 rounds of two
lockers over 50 rows, not 5000, because one multixact serves every row locked by the same set of
transactions. **Member space is not established for a monitoring role**: listing `pg_multixact/members`
needs superuser, and a `pg_monitor` role is refused.

**Replication slots** (s8). With `max_slot_wal_keep_size` set, sampled: `safe_wal_size` and
`pg_current_wal_lsn()`; rate: WAL bytes per day; the date is when `safe_wal_size` reaches zero and the
slot is invalidated (s8 reached `lost`). **Unset**, `safe_wal_size` is NULL and nothing invalidates the
slot; the limit is the disk holding `pg_wal`, which this tool cannot read without file access, so it is
reported as retained WAL growing, not as a date.

## Limits that do not have a rate

- **Passwords** (s9): `rolvaliduntil` is a fixed date, [3](../scenarios/evidence/s9_valid_until.pg18.txt) days away for
  `lr_scen_soon`. No projection; `infinity` and NULL never expire. Expiry refuses password logins only.
- **Partitions** (s7): the last range partition's upper bound is a fixed boundary, `2026-03-01` in s7,
  with no projection. Non-time keys are skipped.
- **Connections** (s10): a peak against a limit, per server, per role and per database, not a slope.
  s10's role had [2](../scenarios/evidence/s10_connection_headroom.pg18.txt) of 2 in use while the server had
  [97](../scenarios/evidence/s10_connection_headroom.pg18.txt) slots for ordinary roles. Reported as the highest use over the
  window once there is history; 0.1 has none, so it reports the current count, labelled "current, not a
  peak". Since 0.8.0 the history comes from `limit_runway_sample_connections()`, every minute, and the
  row is the highest count over `limit_runway.peak_window` (default 7 days), state "peak" (s22,
  docs/history.md). Counting needs `pg_read_all_stats`; without it a role's counts would read low, so they are "not
  established" instead (INSTALL.md).

- **Idle slots** (s21, PostgreSQL 18 and later): `idle_replication_slot_timeout` invalidates a slot
  that has been inactive longer than the setting, at the first checkpoint after that, physical and
  logical alike. It is a fixed date, `inactive_since` plus the timeout, so it needs no samples. The
  PostgreSQL 18 documentation excludes slots that reserve no WAL and synced standby slots, and so does
  the finding. 0, the default, turns it off, and 14 to 17 have no such setting. A slot with
  `max_slot_wal_keep_size` set takes whichever date is sooner; past the timeout it is class 1, "about
  to be invalidated", and after the checkpoint it reads `wal_status = 'lost'` with
  `invalidation_reason = 'idle_timeout'`, measured on 18.7 and 19.0 in s21.

- **The shared lock table** (s28, 0.10.0): a peak, not a slope. Its size is
  `max_locks_per_transaction` x (MaxBackends + `max_prepared_transactions`) locked objects, with twice
  that many holder entries. MaxBackends follows each major's `InitializeMaxBackends()`: on 14 to 16
  `max_connections` + `autovacuum_max_workers` + 1 + `max_worker_processes` + `max_wal_senders`; on 17
  the same with + 2 for the 1; on 18 and 19 `autovacuum_worker_slots` in place of
  `autovacuum_max_workers`. Measured with advisory locks from one session at default settings (100
  connections): 14 failed after 12,880 against a size of 7,808, 15 after 12,784, 16 after 12,832, 17
  after 13,008 against 7,872, 18 after 14,912 against 8,704, and 19.0, whose default
  `max_locks_per_transaction` is 128, after exactly its size, 17,408: 19 allocates every shared hash
  table in full and never grows one. On every version a new connection then failed with "out of shared
  memory". Past the size on 14 to 18 is class 1 "past its size", since the failure point depends on
  spare shared memory others also use; at the size on 19 it is "full".
- **The `NOTIFY` queue** (s29, 0.10.0): a peak, against 1048576 pages before 17 and
  `max_notify_queue_pages` from 17. Measured with 64 pages on 17 to 19: `pg_notification_queue_usage()`
  climbed with a listener idle in a transaction, the sender got the server's `WARNING` at half full
  naming that process, and at 1 the next `COMMIT` failed with "too many notifications in the NOTIFY
  queue". The queue emptied as soon as the listener committed. A listener whose client did not read
  held it too, on 14 to 19: its backend read state `idle`, `wait_event` `ClientWrite`, with a
  transaction open and `backend_xmin` set. That shape is named as the holder; an idle-in-transaction
  session only as a candidate, since whether it listens is not visible.
- **TOAST value IDs** (s30, 0.10.0): an estimate, never a count. Measured on 14 to 19: after `VACUUM`,
  the TOAST table's `reltuples` is the chunk count (18,000 for 6,000 values of two and four chunks);
  `ANALYZE` of the table does not touch it; `chunk_id` is an `oid`, so the limit is the OID range above
  the 16,384 reserved, 4,294,950,912. The table's owner is refused the `pg_toast` schema, so only a
  superuser or `pg_read_all_data` can sample it. A TOAST table never vacuumed is not read by the
  findings (autovacuum vacuums one on inserts alone, long before it holds a share of the limit).
- **Columns** (s31, 0.10.0): a count, not a rate. Measured on 14 to 19: `pg_class.relnatts` counts
  dropped columns, `VACUUM FULL` keeps them (1600 before and after), a `CREATE TABLE AS` copy starts again
  from its live columns, a partition keeps its own count, and the next `ADD COLUMN` fails with "tables
  can have at most 1600 columns".

## Reading the two slopes directly

`limit_runway_findings()` carries one date and one sentence. When the 7-day and 24-hour slopes differ
by more than a factor of two, the finding says both dates. To see the raw pair, use:

```sql
SELECT * FROM limit_runway_rate('sequence', 'public.orders_id_seq');
```

It returns `samples`, `epoch`, `segment_start`, the newest observation, `rate_7d`, `rate_24h`,
`rate_source` (`none`, `7-day`, `24-hour`, `both`, `disagree` or `flat`), the `disagree` flag and
both projected dates. `until_date` is the date the finding would rank: the sooner of the two when
they disagree, otherwise the available slope. No row means the series has never been sampled. This is
a new function rather than extra columns on `limit_runway_findings()`, because a function's row type
cannot be extended without dropping and recreating it.
