# Installing pg_limit_runway

**For: whoever installs it and whoever grants a monitoring role access to it.**

## Requirements

| | |
|---|---|
| PostgreSQL | **14 or later.** On 13 and earlier `CREATE EXTENSION` refuses, and says why. 14 reaches upstream end of life on 2026-11-12 and stays supported until PostgreSQL 19 is stable. Tested on 14 to 19, where 19.0 is the newest PostgreSQL major. Newer features degrade per feature: `reserved_connections` exists on 16 and later, and on 14 and 15 the connection limit counts `superuser_reserved_connections` alone and says so. |
| Preloaded libraries | None. Pure SQL, no restart. |
| Privileges to install | A superuser, for `CREATE EXTENSION`. |

## Install

## Alternative: the generated script route

If `CREATE EXTENSION` is not available, install from [`scripts/sql/install.sql`](scripts/sql/install.sql)
with `psql -f`; `scripts/sql/uninstall.sql` and `scripts/sql/migrate.sql` sit beside it. It installs into `public` and records
its version in `limit_runway_script_install`. `CREATE EXTENSION` remains the default. Do not mix the
two routes in one database. Full rules: [docs/script-install-route.md](docs/script-install-route.md).


```bash
git clone https://github.com/apjapj/pg_limit_runway.git
cd pg_limit_runway
sudo make install            # copies the control file and every release and update script
```

```sql
CREATE EXTENSION pg_limit_runway;
SELECT * FROM limit_runway_text();
```

Sequences, foreign keys and partitions are read in the database it is installed in; transaction ids,
slots, connections and passwords are cluster-wide and appear in every database it is installed in.

On PostgreSQL 19 and later `limit_runway_findings()` also reads `pg_catalog.pg_stat_lock` for the
optional lock fast-path overflow row. That view is readable by any role, so no extra grant is needed;
it is consulted only when the server is 19 or later and the view exists. PostgreSQL 14 to 18 never read
it and produce no lock row, so their findings are unchanged.

From 0.1: `ALTER EXTENSION pg_limit_runway UPDATE TO '0.2';`. It adds the history and replaces
`limit_runway_findings()` in place, so the grants below survive it.

From 0.3.0: `ALTER EXTENSION pg_limit_runway UPDATE TO '0.4.0';`. It adds `limit_runway_command()` and
the `from_date` column on the findings. A `RETURNS TABLE` function's row type cannot be changed in
place, so this update drops and recreates `limit_runway_findings()`, and with it the `limit_runway` view
and `limit_runway_text()`, which depend on it. Dropping them drops their grants: re-issue
`GRANT SELECT ON limit_runway` and `GRANT EXECUTE ON FUNCTION limit_runway_text(...)` (and on
`limit_runway_command(...)` if you want it) after updating. The next section lists them.

From 0.4.0: `ALTER EXTENSION pg_limit_runway UPDATE TO '0.4.1';`. It changes one function body
(`limit_runway_command_row()`, a quoting fix) with `CREATE OR REPLACE`, so nothing is dropped and no
grant is affected: the re-grant above is only for the 0.3.0 step. An installation at 0.3.0 updates
through each step in order, and `ALTER EXTENSION pg_limit_runway UPDATE` with no `TO` runs the whole
chain.

From 0.4.1: `ALTER EXTENSION pg_limit_runway UPDATE TO '0.5.0';`. It adds `level` and
`previous_level` to the `alerting` payload and sends an escalation as `alerting` rather than the
reserved `escalated`; both functions change with `CREATE OR REPLACE`, so nothing is dropped and no
grant is affected.

From 0.5.0: `ALTER EXTENSION pg_limit_runway UPDATE TO '0.5.1';`. It makes
`limit_runway_sequences()` require `USAGE` on a sequence's schema as well as `SELECT` on the
sequence, so a sequence the caller cannot reach, such as `cron.jobid_seq`, is reported unreadable
instead of raising. One `CREATE OR REPLACE`; no grant is affected.

From 0.5.1: `ALTER EXTENSION pg_limit_runway UPDATE TO '0.5.2';`. It reads composite foreign
keys, one column pair at a time, so a multi-column key's `int4` child column against a `bigint`
parent is reported rather than skipped. Two `CREATE OR REPLACE` bodies; no grant is affected.

From 0.5.2: `ALTER EXTENSION pg_limit_runway UPDATE TO '0.6.0';`. It adds
`limit_runway_unwatched()`, which names the integer primary-key and unique-index columns with no
sequence, instead of skipping them. One `CREATE FUNCTION`; no existing object or grant changes. The
function is closed to `PUBLIC`; grant `EXECUTE` to the role that should see the list.

From 0.6.0: `ALTER EXTENSION pg_limit_runway UPDATE TO '0.7.3';`. The chain reaches 0.7.2 and then
the 0.7.3 path, which replaces the body of `limit_runway_findings()` to add the optional PostgreSQL 19
lock fast-path overflow finding; no row type or grant changes.
From 0.7.0 or 0.7.1: `ALTER EXTENSION pg_limit_runway UPDATE TO '0.7.2';` reaches the 0.7.2 release,
then `ALTER EXTENSION pg_limit_runway UPDATE TO '0.7.3';` uses the direct path.

From 0.7.3: `ALTER EXTENSION pg_limit_runway UPDATE TO '0.8.0';`. It replaces the body of
`limit_runway_findings()` (connection peaks, and the idle-slot date on PostgreSQL 18 and later) and
adds `limit_runway_sample_connections()`. `CREATE OR REPLACE` keeps every existing grant; the new
sampler is closed to `PUBLIC`, so grant it as in the next section.

From 0.8.0: `ALTER EXTENSION pg_limit_runway UPDATE TO '0.9.0';`. `limit_runway_findings()` gains three
columns (`rate_span`, `observed_at`, `read_via`), so, as in the 0.3.0 step, it is dropped and recreated
with the `limit_runway` view and `limit_runway_text()`, and their grants go with them. The internal
`limit_runway_command_row()` gains an argument and is recreated too. The update prints a `WARNING` with
the exact `GRANT` to re-issue for every role that held one; run those after it. It does not re-issue
them itself, because a grant made inside an extension script counts as the extension's own and a dump
and restore would lose it. A view or function of yours that depends on `limit_runway` or
`limit_runway_findings()` stops the update before anything changes, and the error names it: drop it,
update, recreate it. `limit_runway_rate()`, `limit_runway_unwatched()`, `limit_runway_sample()` and
`limit_runway_command()` keep their row types and their grants.

From 0.9.0: `ALTER EXTENSION pg_limit_runway UPDATE TO '0.9.1';`. Only the open helper
`limit_runway_keys()` is dropped and recreated (it gains the column `not_counter`); it comes back with
the default `EXECUTE`, and the update prints a `WARNING` if you had changed that. `limit_runway_findings()`,
`limit_runway_unwatched()` and `limit_runway_sample()` are replaced in place and keep every grant. History
rows already recorded for a key that is now no counter stay until `limit_runway_prune()` ages them out;
nothing reads them.

From 0.9.1: `ALTER EXTENSION pg_limit_runway UPDATE TO '0.10.0';`. Three open helpers are new
(`limit_runway_lock_table()`, `limit_runway_notify_queue()` and `limit_runway_toast_values()`);
`limit_runway_findings()`, `limit_runway_sample()`, `limit_runway_sample_connections()` and
`limit_runway_command_row()` are replaced in place and keep every grant. No table changes.

## Sampling, for dates (0.2)

A projected date needs samples. Schedule the sampler hourly, as a role with the grants in the next
section plus the two on the history:

```sql
GRANT SELECT, INSERT ON limit_runway_history TO sampler;
GRANT EXECUTE ON FUNCTION limit_runway_sample(timestamptz) TO sampler;
GRANT EXECUTE ON FUNCTION limit_runway_prune(interval)     TO sampler;   -- and DELETE, below
GRANT DELETE ON limit_runway_history TO sampler;

-- with pg_cron, in the database the extension is installed in:
SELECT cron.schedule('limit_runway_sample', '0 * * * *', 'SELECT * FROM limit_runway_sample()');
SELECT cron.schedule('limit_runway_prune',  '30 3 * * *', 'SELECT limit_runway_prune()');
```

### How much history a date needs (0.9.0)

A projected date is given only once the samples behind it span `limit_runway.min_span`, default
`1 day`. Until then a finding goes by the share of the limit used and says when its first date can
come. Set it per database or per role like any custom setting, for example
`ALTER DATABASE app SET limit_runway.min_span = '3 days';`. A longer minimum gives fewer false dates
and later warnings; `0` gives back the 0.8.0 behaviour of a date from any two samples.

### How many keys one call reads (0.9.1)

Each key is read through its index and its locks are given back at once, but on a server with many
thousands of tables one call still reads only `limit_runway.key_reads` keys, default `1000`, riskiest
first: keys already sampled, then `int2`, `int4` and `int8` keys, the tables with most rows first. The
rest are one not-established finding, `keys not read`, and `limit_runway_unwatched()` names them. To
read them all, raise it per database or role, for example
`ALTER DATABASE app SET limit_runway.key_reads = 25000;`; each key costs a few index lookups. A
partitioned key whose one read would lock more relations than a tenth of the lock table is not read
whatever the setting, and its finding says how many.

Whether a sequence is behind its data (its next value already taken) is one more index read per
sequence. A table that has never been vacuumed or analyzed and whose file is empty costs no read, and one call reads at most
`limit_runway.data_reads` of the rest, default `5000`, about 2 s on a busy server. The sequences past it
are still reported against their own limits; whether they are behind their data is one not-established
finding, `sequences not read against their data`. Raise it the same way to read them all.

Since 0.10.0 those optional per-relation reads (file sizes, behind-the-data reads, key reads and TOAST
samples) also stop at `limit_runway.time_budget`, an interval, default `20s`, counted from the start of
the statement, or at two thirds of `statement_timeout` where that is less, so a slow server returns
its answer before the timeout cancels all of it. What was left is one not-established finding per
kind: `relations not sized`, `sequences not read against their data`, `keys not read` and `TOAST
tables not sampled`. Sequence limits, wraparound, connections and the server-wide counts are always
read. `SELECT * FROM limit_runway_time_budget();` shows the budget in force.

### Connection peaks (0.8.0)

Connection headroom is a peak, and an hourly sample misses a five-minute storm, so connections have
their own light sampler, meant to run every minute. It reads `pg_stat_activity` and the connection
limits, nothing else, and writes a row only for a new high in the clock hour, the first sample of the
hour, or a changed limit. It needs `pg_read_all_stats` (which `pg_monitor` includes); without it, it
records no connection count and returns `not_established = 1` on its `connections` row.

Since 0.10.0 the same call records the shared lock table and the `NOTIFY` queue, by the same rule, as
kinds `lock table` and `notify queue`, and returns one row per kind. Neither needs a grant: `pg_locks`
and `pg_notification_queue_usage()` are readable by any role. A full lock table refuses every new
connection, so the minute sample taken before it filled is the only reading there can be.

```sql
GRANT EXECUTE ON FUNCTION limit_runway_sample_connections(timestamptz) TO sampler;
GRANT pg_read_all_stats TO sampler;

SELECT cron.schedule('limit_runway_connections', '* * * * *', 'SELECT * FROM limit_runway_sample_connections()');
```

The findings then report the highest count over `limit_runway.peak_window`, default `7 days`
(`SET limit_runway.peak_window = '14 days'` changes it; keep it inside the prune window). Without
samples, a connection row is the count at the moment it runs, labelled "current, not a peak".

`limit_runway_prune()` keeps 35 days by default: a week for the slope and a month to explain a date.
Sequences are sampled from 10% used; `SET limit_runway.sample_min_used = 0.05` (or in the role's or
database's settings) changes that, and a sequence already sampled is always sampled again, so its
series never loses its start.

The sampler runs with its caller's rights. Without `SELECT` and `INSERT` on the history it refuses and
names the grant. A sequence the role cannot read is not recorded at all and is counted as not
established in what it returns, so a series is never pulled down by a role that saw less. A reader
needs `SELECT` on the history to see rates; without it the view says rates are not established.

A role that only prunes needs `SELECT` as well as `DELETE` on `limit_runway_history`, because the
prune's `WHERE sampled_at < ...` reads that column. The sampler above already has `SELECT`:

```sql
GRANT SELECT, DELETE ON limit_runway_history TO prune_role;
GRANT EXECUTE ON FUNCTION limit_runway_prune(interval) TO prune_role;
```

## Grants for a monitoring role

Nothing is open by default: the view has no grant and the two functions are not executable by PUBLIC,
the same convention as pg_lock_tree and pg_bloat_cause. The minimum is:

```sql
GRANT SELECT ON limit_runway TO monitoring;
GRANT EXECUTE ON FUNCTION limit_runway_findings(numeric, interval),
                          limit_runway_text(numeric, interval) TO monitoring;
-- to run the statements the Act stage returns (paste them, or SELECT command ... \gexec):
GRANT EXECUTE ON FUNCTION limit_runway_command(numeric),
                          limit_runway_command_row(integer, text, text, timestamptz, timestamptz, numeric, numeric),
                          limit_runway_urgency(integer, timestamptz, numeric, interval) TO monitoring;
GRANT pg_read_all_stats TO monitoring;       -- connection counts (pg_monitor includes it)
GRANT SELECT ON limit_runway_history TO monitoring;   -- rates and projected dates (0.2)
```

and, for sequences and partitions, one of:

```sql
GRANT pg_read_all_data TO monitoring;        -- every table and sequence, read-only
-- or, narrower, per schema:
GRANT USAGE ON SCHEMA app TO monitoring;
GRANT SELECT ON ALL SEQUENCES IN SCHEMA app TO monitoring;
GRANT SELECT ON ALL TABLES IN SCHEMA app TO monitoring;
```

What each one is for, and what the role gets without it:

| Grant | Why | Without it |
|---|---|---|
| `SELECT ON limit_runway` and `EXECUTE` on the readers, the Act command and its two callees (`limit_runway_command_row()` and `limit_runway_urgency()`) | PostgreSQL checks every function called with the caller's rights against the role using it, so `SELECT` alone still fails on `limit_runway_findings()`, and `limit_runway_command()` fails without `limit_runway_command_row()` and `limit_runway_urgency()` | refused: `permission denied` |
| `pg_read_all_stats` | to see which sessions are client connections, and whose. Measured on 14 and 18: without it a role sees other sessions with their type, user and database hidden, and would count 0 connections of N | one row, connections "not established", and no counts |
| `SELECT ON limit_runway_history` (0.2) | rates and projected dates are fitted to the samples | one row, rates "not established", and 0.1's findings otherwise |
| `SELECT` on sequences | reading a sequence's position (its `last_value` and `is_called`) needs it | one row naming the sequences it cannot read, "not established" |
| `SELECT` on tables, and `USAGE` on their schema | whether a sequence is behind its data is read from the column's index, and whether a DEFAULT partition holds rows from the partition: both are reads of the table | one row naming those columns, and a note on the partition, "not established" |
| `SELECT` on a key column the application numbers (0.9.0) | its highest value is read through the btree index that leads with it | a "not established" row for that key, naming the table |
| `pg_read_all_stats` again (0.10.0) | to name which session holds the `NOTIFY` queue back | the queue row carries an unknown saying the holder is not established |
| superuser or `pg_read_all_data` (0.10.0) | to sample a TOAST table for the value estimate: it needs `SELECT` on the TOAST table and `USAGE` on `pg_toast`, which the table's owner does not have (measured on 14 to 19) | the estimate is the chunk count, the most there can be, and `read_via` says so |
| superuser, or `EXECUTE ON FUNCTION pg_ls_dir(text)` | to count MultiXact member segment files | member space "not established". With it, still "not established" in 0.1, which counts the files but does not compute the limit, so the grant is not worth making for 0.1 |

**Ten helpers are open.** `limit_runway_sequences()`, `limit_runway_projection()`,
`limit_runway_project()`, since 0.9.0 `limit_runway_keys()` and `limit_runway_min_span()`, since 0.9.1
`limit_runway_relation_sizes()`, and since 0.10.0 `limit_runway_lock_table()`,
`limit_runway_notify_queue()`, `limit_runway_toast_values()` and `limit_runway_time_budget()`, keep the
default `EXECUTE` for `PUBLIC`: `limit_runway_findings()` calls them
with its caller's rights, so a role granted the readers must be able to call them, and an update from
0.1 must not take that away. They show nothing beyond the caller's own privileges: a sequence it cannot
read comes back with no figures, and the history is behind its own `SELECT` grant. `limit_runway_command()`
is closed like the readers, and its internal per-row derivation, `limit_runway_command_row()`, and
the urgency ladder, `limit_runway_urgency()`, are closed too. They run with the caller's rights when
`limit_runway_command()` calls them, so the monitoring grant above includes `EXECUTE` on both; the
first is the seam the per-kind test uses and is not meant to be called directly.

**Why not SECURITY DEFINER.** The functions only read. As definer they would show every sequence and
every session to any role granted EXECUTE, bypassing the privileges above, and the notes telling a role
what it cannot see could never fire. So they run with the caller's rights and say what those rights hide.

`test/01_limit_runway.sql` asserts this as real roles: a role with no grants is refused; a role with the
grants and `pg_monitor` but no table access reads the view and gets the not-established rows for member
space and the tables it cannot read; a role with the grants but without `pg_read_all_stats` gets
connections "not established" and no counts.

Nothing else is needed. `pg_class`, `pg_sequence`, `pg_partitioned_table`, `pg_database`, `pg_roles` and
`pg_replication_slots` are readable by any role, and so, for 0.9.0's counts and sizes, are
`pg_prepared_xacts`, `pg_stat_get_wal_senders()` and `pg_relation_size()` (measured as a role with no
grants on 14 and 19: the WAL sender count and other owners' relation sizes come back in full).

## Grants for an alerter role

An alerter calls `limit_runway_notify()` and `limit_runway_notify_resolved()` and keeps the state in
`limit_runway_alert`. The minimum for both senders to run is:

```sql
GRANT EXECUTE ON FUNCTION limit_runway_notify(text, interval, numeric),
                          limit_runway_notify_resolved(text, interval, numeric),
                          limit_runway_findings(numeric, interval),
                          limit_runway_urgency(integer, timestamptz, numeric, interval) TO alerter;
GRANT SELECT, INSERT, UPDATE, DELETE ON limit_runway_alert TO alerter;
```

Both senders are closed to `PUBLIC` and run with the caller's rights, like the readers and the
urgency ladder they call. The table privileges are needed separately: onset inserts a row,
escalation updates the high-water mark, and a cleared notification reads and deletes it.

To see the same findings as a monitoring role, an alerter also needs the read grants from the
monitoring section: `pg_read_all_stats` for connection findings, `SELECT` on
`limit_runway_history` for rates and projected dates, and the sequence/table reads for sequence and
partition findings. Read grants do not let a sender run without the grants above, and the grants
above do not reveal a limit the role cannot read.

| Grant | Why | Without it |
|---|---|---|
| `EXECUTE` on `limit_runway_notify()` | onset and escalation sender | `permission denied for function limit_runway_notify` |
| `EXECUTE` on `limit_runway_notify_resolved()` | cleared sender | `permission denied for function limit_runway_notify_resolved` |
| `EXECUTE` on `limit_runway_findings()` | both senders call the findings reader | `permission denied for function limit_runway_findings` |
| `EXECUTE` on `limit_runway_urgency()` | both senders call the ladder | `permission denied for function limit_runway_urgency` |
| `SELECT` on `limit_runway_alert` | read the previous urgency and subjects | `permission denied for table limit_runway_alert` |
| `INSERT` on `limit_runway_alert` | store an onset | `permission denied for table limit_runway_alert` |
| `UPDATE` on `limit_runway_alert` | update the high-water mark on escalation | onset succeeds; escalation fails with `permission denied for table limit_runway_alert` |
| `DELETE` on `limit_runway_alert` | forget a cleared subject | onset succeeds; cleared fails with `permission denied for table limit_runway_alert` |
| `pg_read_all_stats` | connection findings (optional read grant) | connections are `not established`, not counted low |
| `SELECT` on `limit_runway_history` | rates and projected dates (optional read grant) | rates and dates are `not established`; date-based alerts cannot fire |
| `SELECT` on sequences and tables, and `USAGE` on their schema | sequence and partition findings (optional read grants) | those findings are `not established` |

## What it reads, and what it never does

- **Reading never writes.** Only `limit_runway_sample()`, `limit_runway_sample_connections()` and
  `limit_runway_prune()` are VOLATILE, and they write only `limit_runway_history`. The readers name fixes (`SELECT setval(...)` for a sequence
  behind its data) as text to run by hand, and never run them.
- **Never waits.** The functions run with `lock_timeout = 1s`; a table or sequence it cannot lock in time becomes
  "not established" rather than a stalled monitor.
- **Never scans a table.** The reads of table data per sequence are the end entry of an index whose
  leading column is the sequence's column (`ORDER BY col DESC LIMIT 1`, or `ASC` for a descending
  sequence) and one lookup of the next value in that index. With no such index, behind-the-data is "not
  established". The DEFAULT partition check stops at the first row.
- **A date only from samples.** Without two samples in one unbroken series that moved, a limit is "no
  rate yet" or "not moving", ordered by the share used. A sample consumes one transaction id, the
  INSERT's, and reads no table: measured over 10,000 sequences in s19, in about a second.

## Uninstall

```sql
DROP EXTENSION pg_limit_runway;
```

It drops `limit_runway_history` and its samples with it. They are registered with `pg_dump`, so a dump
taken before keeps them.
