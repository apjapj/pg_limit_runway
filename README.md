# pg_limit_runway

[![CI](https://github.com/apjapj/pg_limit_runway/actions/workflows/ci.yml/badge.svg)](https://github.com/apjapj/pg_limit_runway/actions/workflows/ci.yml)
[![Licence: PostgreSQL](https://img.shields.io/badge/licence-PostgreSQL-blue.svg)](LICENSE)

**Which hard limit will we hit next, and when?** Every hard limit in the database, and the date each one is reached.

![Terminal output of pg_limit_runway 0.9.0 on PostgreSQL 18: a sequence at 93% of the integer limit with a run-out date from two days of samples, a key the application numbers at 99.7% with no date, a partitioned table whose last partition ends on a known date, and the ALTER TABLE ... TYPE bigint fix for the key with its cost.](https://github.com/apjapj/pg_incident_watch/raw/main/images/pg_limit_runway.png)

Part of [pg_incident_watch](https://github.com/apjapj/pg_incident_watch). Pure SQL, `CREATE EXTENSION pg_limit_runway`, no
restart, no `shared_preload_libraries`. Status: **0.10.0** (unreleased), with history, projected
dates (from at least a day of samples, by default), alerting and the statements to act on them, tested on PostgreSQL 14 to 19, where 19.0 is the
newest PostgreSQL major (`19.0`). Connection headroom is the peak over the last 7 days once the
minute sampler runs. On PostgreSQL 18 and later an idle slot gets the date
`idle_replication_slot_timeout` invalidates it. On PostgreSQL 19 and later an optional lock fast-path
overflow finding reads `pg_stat_lock`; PostgreSQL 14 to 18 are unchanged and never read that view. Install and
grants: [INSTALL.md](INSTALL.md). What changed in each release: [CHANGELOG.md](CHANGELOG.md).
Changing it or releasing it: [CONTRIBUTING.md](CONTRIBUTING.md).

## PostgreSQL 13 and older

PostgreSQL 13 and older are not supported. On PostgreSQL 13.23 (2026-10-29), `CREATE EXTENSION
pg_limit_runway` fails with:

```text
PostgreSQL 13 and older: needs PostgreSQL 14 or later; this is 13.x
```

## Quick start

```bash
pgxn install pg_limit_runway          # from PGXN; or `sudo make install` from a clone or the PGXN zip
```

```sql
CREATE EXTENSION pg_limit_runway;
SELECT * FROM limit_runway_text();     -- every limit, soonest first, as sentences
SELECT * FROM limit_runway_command();  -- the statement for each finding; returned, never run
SELECT * FROM limit_runway_sample();   -- schedule this: a projected date needs at least two samples
```

Grants, scheduling with `pg_cron` and the monitoring role are in [INSTALL.md](INSTALL.md); how a
rate becomes a date is in [docs/rate.md](docs/rate.md) and [docs/history.md](docs/history.md).
How the extension was built, step by step, is in [docs/how-it-was-built.md](docs/how-it-was-built.md).

## Install

`CREATE EXTENSION pg_limit_runway` is the default. If the extension files cannot be installed, or
`CREATE EXTENSION` is not available, use the generated alternative route in
[`scripts/sql/install.sql`](scripts/sql/install.sql); `scripts/sql/uninstall.sql` and
`scripts/sql/migrate.sql` sit beside it. It installs into `public`, records its version in
`limit_runway_script_install`, and is documented in
[docs/script-install-route.md](docs/script-install-route.md). It is not the default, and the two
routes must not be mixed in one database.

<!-- BEGIN family section: generated from scripts/family.toml by scripts/family-section.py; edit the list, not this text -->
## The family

pg_limit_runway is one of a family of small, pure-SQL PostgreSQL extensions. Each one answers one question and installs on its own. Any combination can share a database. The family at the time of this release:

| Extension | Question it answers |
|---|---|
| [pg_lock_tree](https://github.com/apjapj/pg_lock_tree) | What is stuck right now? |
| [pg_bloat_cause](https://github.com/apjapj/pg_bloat_cause) | What is keeping dead rows from being cleaned up? |
| **pg_limit_runway** (this extension) | Which hard limit will we hit next, and when? |
| [pg_migration_guard](https://github.com/apjapj/pg_migration_guard) | Will this change lock production? |
| [pg_config_risk](https://github.com/apjapj/pg_config_risk) | Which setting is putting my data at risk? |
| [pg_query_regress](https://github.com/apjapj/pg_query_regress) | What got slower since yesterday? |
| [pg_index_waste](https://github.com/apjapj/pg_index_waste) | Which indexes cost more than they give? |
| [pg_slow_cause](https://github.com/apjapj/pg_slow_cause) | What in this plan is making the query slow? |
| [pg_wal_pressure](https://github.com/apjapj/pg_wal_pressure) | Why is WAL piling up? |
| [pg_lag_cause](https://github.com/apjapj/pg_lag_cause) | Why is the standby behind? |
| [pg_upgrade_ready](https://github.com/apjapj/pg_upgrade_ready) | What will break when I upgrade? |
| [pg_privilege_drift](https://github.com/apjapj/pg_privilege_drift) | Who can do more than they should? |
| [pg_connection_cause](https://github.com/apjapj/pg_connection_cause) | Who is using all the connections? |
| [pg_corruption_scope](https://github.com/apjapj/pg_corruption_scope) | What is damaged, and how far does it go? |

The current list, the shared alert format and the reference listener are in [pg_incident_watch](https://github.com/apjapj/pg_incident_watch). That repository also has the script that installs the extensions together in one database and runs their tests.
<!-- END family section -->

## Overview

Some outages arrive on a schedule. A percentage full tells you little; "runs out on 14 March at the
current rate" tells you when to schedule the fix. pg_limit_runway samples everything with a hard
limit and reports when each will be reached, soonest first.

### The limits it watches

| Limit | What "runs out" means | Where the evidence is |
|---|---|---|
| **`int4` / `int2` sequences and identity columns** | `nextval()` fails, or the value no longer fits the column | `pg_sequence`, the sequence's own `last_value`/`is_called`, `pg_attribute`, `pg_depend` (to tie a sequence to its column). A sequence is tied to a column by `ALTER SEQUENCE ... OWNED BY` and **not** by a column `DEFAULT`: without it there is no dependency, the column's limit is invisible, and the sequence is measured against its own `MAXVALUE`, which reports room the next insert does not have. See [docs/rate.md](docs/rate.md) |
| **`int4` foreign keys pointing at widened keys** | The parent is `bigint`, the child column is still `int4`, and inserts fail once the parent passes 2^31 | `pg_constraint` (`conkey`, `confkey`) joined to both columns' types. A composite key is read pair by pair, so only a pair whose child column is `int4` and parent column `bigint` is a finding |
| **Transaction ID wraparound** | The server refuses new XIDs | `age(datfrozenxid)`, `age(relfrozenxid)` per table |
| **MultiXact wraparound** | The same, for MultiXact IDs, and also MultiXact member space | `mxid_age(datminmxid)`, database level. `relminmxid` is per table and is not read: the limit is the database's, so there is no per-table MultiXact finding |
| **Time-range partitions** | Inserts beyond the last partition fail, or land in DEFAULT | `pg_partitioned_table`, `pg_inherits`, `pg_get_expr(relpartbound, ...)` |
| **Replication slots near invalidation** | The slot is invalidated and its consumer must be rebuilt | `pg_replication_slots.wal_status`, `safe_wal_size`, `max_slot_wal_keep_size`; on PostgreSQL 18 and later also `inactive_since` and `idle_replication_slot_timeout`, which give an idle slot a fixed invalidation date |
| **Connection headroom** | New connections are refused | `max_connections`, `superuser_reserved_connections`, `reserved_connections` (PG 16+), per-role `rolconnlimit`, per-database `datconnlimit`, `pg_stat_activity`; reported as the peak over the last 7 days once `limit_runway_sample_connections()` runs every minute |
| **Lock-table fast-path overflow (PostgreSQL 19+)** | Relation locks that do not fit the per-backend fast-path slots spill into the shared lock table, where many locks can exhaust it | `pg_stat_lock.fastpath_exceeded`, `waits`, `wait_time` and `max_locks_per_transaction`; the view exists only on 19 and later, so 14 to 18 produce no lock finding |
| **Role passwords about to expire** | Logins fail | `pg_roles.rolvaliduntil` |
| **Integer keys the application numbers** (0.9.0) | The next higher key does not fit the column | Primary-key and unique `int2`/`int4`/`int8` columns with no sequence: the highest value, read through the end of a valid btree index that leads with the column (one leaf page, never a table scan). A key with no such index, or that the role cannot read, gets its own "not established" row saying so. Since 0.9.1 a later column of a composite key, or a column whose values are spread like a hash or random number, is no counter and no finding; the leading column of a composite key, such as a partitioned table's `(id, created_at)`, is still read |
| **Relation size** (0.9.0) | A table, index, materialized view or TOAST table cannot pass 2^32 - 1 blocks (32 TB at 8 kB); each partition is its own relation | `pg_relation_size(oid, 'main')`, called only where `pg_class.relpages` reaches 1% of the limit or the relation was never vacuumed or analyzed |
| **Replication slots, WAL senders, prepared transactions** (0.9.0) | A new slot, standby, base backup or `PREPARE TRANSACTION` is refused | Counts from `pg_replication_slots`, `pg_stat_get_wal_senders()` and `pg_prepared_xacts` against `max_replication_slots`, `max_wal_senders` and `max_prepared_transactions` (no row when a setting is 0) |
| **The shared lock table** (0.10.0) | Any session that needs one more lock fails with "out of shared memory", and so does every new connection | `pg_locks` rows that are not fast-path (locked objects, and holders over two), against `max_locks_per_transaction` x (MaxBackends + `max_prepared_transactions`), MaxBackends by each major's formula. PostgreSQL 14 to 18 let the table grow into spare shared memory (measured failing at about 1.7 times its size at default settings); 19 does not. Reported as the peak over 7 days once `limit_runway_sample_connections()` runs every minute, because nothing can connect while it is full. Names the process holding the most |
| **The `NOTIFY` queue** (0.10.0) | Every transaction that sent a `NOTIFY` fails at `COMMIT` | `pg_notification_queue_usage()` against `max_notify_queue_pages` (17 and later) or the fixed 1048576 pages before; the peak, as for the lock table. Names a listener blocked writing to a client that does not read, and, as candidates, sessions idle in a transaction; the server log's `WARNING` names the exact process |
| **TOAST value IDs** (0.10.0) | A table cannot store another value out of line once its TOAST table holds about 4 billion; inserts slow down well before | An estimate, never a count: the TOAST table's `reltuples` (chunks) times the share of chunks that start a value in a sample of 100 blocks (ten runs of ten, by TID range: `TABLESAMPLE` is refused on a TOAST table), where the role can read the TOAST table (INSTALL.md says who can); otherwise the chunk count, the most there can be. `read_via` says which |
| **Columns** (0.10.0) | `ALTER TABLE ... ADD COLUMN` fails at 1600 columns | `pg_class.relnatts`, which counts dropped columns: they keep their numbers through `VACUUM FULL`, so a table altered often fills while it looks small |

### What it does not watch

Stated here so a gap is not mistaken for a pass. None of these produces a finding. Most produce
nothing at all; the one exception is the MultiXact member-space figure, which produces a "not
established" row that names what was hidden.

- **Keys with no sequence and no valid index that leads with them.** Reading their highest value would
  be a table scan. Since 0.9.0 every other key with no sequence is read through its index; these get a
  "not established" finding each, and are listed by `limit_runway_unwatched()` with the reason, rather
  than silently skipped.
- **Key columns that are no counter** (0.9.1): a later column of a composite key, such as `id` in
  `(tenant_id, id)`, and a key column whose values are spread like a hash, random or time-based number.
  Their highest value says nothing about running out, so an id numbered per tenant like this is not
  watched. `limit_runway_unwatched()` lists each with the reason.
- **Keys past `limit_runway.key_reads`** (0.9.1): at most 1000 keys numbered by the application are
  read per call, riskiest first, so a server with 20,000 tables never runs out of lock slots. The rest
  are one `keys not read` finding and are named by `limit_runway_unwatched()`; INSTALL says how to
  read more.
- **Behind-the-data reads past `limit_runway.data_reads`** (0.9.1): whether a sequence's next value
  is already taken is read for at most 5000 sequences per call (an empty, never-analyzed table needs no read). The
  rest are one `sequences not read against their data` finding.
- **Reads past `limit_runway.time_budget`** (0.10.0): the optional per-relation reads (file sizes,
  behind-the-data reads, key reads, TOAST samples) stop after 20 s, or two thirds of
  `statement_timeout` where that is less; what was left is one not-established finding per kind.
- **Non-time partition keys.** A partitioned table whose key is not a time range is skipped rather
  than guessed at.
- **Disk space.** Not readable from SQL without file access, so it is out of scope.
- **Per-table MultiXact age.** `relminmxid` is not read; the limit is the database's, and the
  member-space figure is "not established" without superuser or `EXECUTE` on `pg_ls_dir(text)`
  (see [INSTALL.md](INSTALL.md)).
- **A fan-out across databases.** Sequences and partitions are per database; install the extension
  in each database you want covered.
- **Lock fast-path overflow before PostgreSQL 19.** `pg_stat_lock` does not exist before 19; on 14 to
  18 no lock-wait or fast-path counter is read. The shared lock table itself is watched on every
  version since 0.10.0.
- **Which session listens.** No view shows it, so a `NOTIFY` queue row names a session idle in a
  transaction as a candidate only; the server log's `WARNING` names the process furthest behind.
- **An exact TOAST value count.** It would read the whole TOAST table, so the figure is an estimate.

### What a finding looks like

- **Diagnose**: one row per limit, soonest first: what it is, current value, the limit, the observed
  rate, and the projected date, with the sentence form ("`orders.id` (int4) runs out on 14 March at
  the current rate").
- **Act**: the least destructive statement for each. `ALTER TABLE ... ALTER COLUMN ... TYPE bigint`
  is the honest fix for a sequence and also a full table rewrite under `ACCESS EXCLUSIVE`, so the
  command row must say so; `VACUUM (FREEZE)` on the oldest tables for wraparound; `CREATE TABLE ...
  PARTITION OF` with the next range; `ALTER ROLE ... VALID UNTIL` for a password, with the date and
  never a password. The exact statement for each kind, and its note, are settled in
  [docs/act.md](docs/act.md).
- **Detect**: `NOTIFY` on the `limit_runway` channel when a limit crosses into a configured window
  (for example "within 30 days"), again when the window halves, and when it clears, in the shared
  payload format.
- **Review**: the sampled values, which are also where the rate comes from.
