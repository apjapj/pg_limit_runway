# Scenario fixtures

One script per limit, each building the real situation on a scratch server and printing three things:
what the usual check reports, what actually happens (often the error itself), and the evidence a tool
would read. A `PASS`/`FAIL` line asserts each claim; `run.sh` reports a scenario with a FAIL as FAILED.
They exist so that every claim in [docs/rate.md](../docs/rate.md) and [docs/ranking.md](../docs/ranking.md)
can be checked against a run. When `pg_limit_runway` is installed on the server, each scenario also
prints what the extension says about its objects and asserts the finding [docs/ranking.md](../docs/ranking.md)
predicts (`PASS  finding for ...`): state, class, `then` lines and `unknowns`. s3 and s13 check twice, before
and after their sequences run out or wrap; s6 checks as superuser and as a `pg_monitor` role; s8 in both halves.
`scenarios/install-extension.sh <container>` copies it in, md5-verified.

```bash
export PGHOST=127.0.0.1 PGPORT=5818 PGUSER=postgres PGPASSWORD=... LR_CONTAINER=<container>
./scenarios/run.sh            # all, teardown between each; masked evidence to scenarios/evidence/
./scenarios/check-evidence.sh # every linked figure is in its evidence file
```

Run them on a scratch server: s5 burns 110,000 transaction ids, s8 changes `max_slot_wal_keep_size` with
`ALTER SYSTEM` (and resets it), s9 and s10 create roles and a database. `LR_CONTAINER` lets s9 log in over
the container's local socket. The runs below used throwaway containers from the pg_lock_tree matrix
images, started with `postgres -c autovacuum_naptime=10s -c log_autovacuum_min_duration=0`.

| Scenario | What it showed | Differs from what the README assumed? |
|---|---|---|
| `s1_serial_bigint_seq` | a bigint sequence on an int4 column: the usual check says [0.000000](evidence/s1_serial_bigint_seq.pg18.txt)% and the insert fails | **yes**: the failed insert consumed a value, leaving the sequence at [2147483648](evidence/s1_serial_bigint_seq.pg18.txt), past the column's maximum |
| `s2_int2_identity` | [32767](evidence/s2_int2_identity.pg18.txt) rows, then "reached maximum value" | no; the usual check is right here, since an identity sequence takes the column's type |
| `s3_negative_maxvalue_cycle` | descending runs out at min_value; MAXVALUE [1000](evidence/s3_negative_maxvalue_cycle.pg18.txt) on a bigint column; CYCLE wraps and collides | no |
| `s4_widened_parent_fk` | parent bigint past 2^31, child int4: "integer out of range" | no |
| `s5_xid_age` | the snapshot read assigns no xid, `pg_current_xact_id()` does; the forced vacuum runs with autovacuum off | **yes**: the forced vacuum froze nothing with the default `vacuum_freeze_min_age`, so the age did not fall |
| `s6_multixact` | [100](evidence/s6_multixact.pg18.txt) multixacts from 100 rounds over 50 rows; member space unreadable to `pg_monitor` | **yes**: consumption is per distinct locker set, not per row (5000 was predicted) |
| `s7_partitions` | no DEFAULT: insert fails; DEFAULT: insert lands there ([1](evidence/s7_partitions.pg18.txt) row) and the partition can no longer be created; integer key skipped | **yes**: a DEFAULT is not a safety net, it blocks the fix |
| `s8_slot_wal_keep` | unset: `reserved`, `safe_wal_size` NULL; set to 32MB: `unreserved`, then `lost` | no |
| `s9_valid_until` | expired refuses password logins, [3](evidence/s9_valid_until.pg18.txt) days, `infinity` and NULL all log in | **yes**: the expired role still logs in over a trusted socket |
| `s10_connection_headroom` | role at [2](evidence/s10_connection_headroom.pg18.txt) of 2 and database at 1 of 1 while the usual check shows plenty | **yes**: superusers are exempt from both limits |
| `s12_sequence_behind_data` | explicit ids loaded, sequence never advanced: the usual check exceeds 100% and the next default id collides | **yes**, found by the maintainer: the sequence is *behind* the data, a state to report with its fix, not a projection |
| `s11_two_limits` | a partition already failing beside an int2 identity with [6](evidence/s11_two_limits.pg18.txt) left | the ordering case for [docs/ranking.md](../docs/ranking.md) |
| `s13_descending_cycle_and_step` | a descending CYCLE sequence counted [4](evidence/s13_descending_cycle_and_step.pg18.txt) values before the wrap, and 4 inserts then succeeded; a descending sequence by 3 at [2](evidence/s13_descending_cycle_and_step.pg18.txt) above its floor fails on its next call | **yes**, from the maintainer's review of 0.1: the count was right for the cycling case and wrong for any step other than 1, which 0.1 now counts in calls |
| `s14_sequence_at_its_own_limit` | a sequence at its own MAXVALUE or MINVALUE has no next value, so the exhausted sentence names none | from the maintainer's review of 0.1 |
| `s15_sampled_rate` | 0.2: three samples a day apart with 100 real inserts between: [100](evidence/s15_sampled_rate.pg18.txt) calls a day, 650 left, six and a half days, ranked after a password three days out | the first projected date: dates share one timeline |
| `s16_series_restart` | 0.2: a sequence restored backwards starts a new epoch, and the rate is the [50](evidence/s16_series_restart.pg18.txt) a day since, never a slope across the reset; a raised MAXVALUE starts one too | the rule rate.md asked for |
| `s17_rates_disagree` | 0.2: [16.43](evidence/s17_rates_disagree.pg18.txt) a day over the week, 50 over the last day (0.9.0: a full day, the minimum a slope needs for a date): both rates and both dates, ranked by the sooner | **yes**: it caught the 7-day window losing its anchor to the last tick's lateness, now 10% wide |
| `s18_sampler_rights` | 0.2: no grant on the history, the sampler refuses and names it; a sequence it cannot read is counted as not established and recorded as nothing | the caller's rights, as the maintainer decided |
| `s19_sampler_cost` | 0.2: one sample over 10,000 sequences records the [100](evidence/s19_sampler_cost.pg18.txt) past 10% and consumes exactly one xid | the budget docs/history.md asked to be measured first |
| `s20_composite_fk` | a composite foreign key's `int4` child column against a `bigint` parent: the usual check says [0.000000](evidence/s20_composite_fk.pg18.txt)% used, the insert fails with "integer out of range", and 0.5.2 names the pair; the command then makes the insert succeed | **yes**, found by review: 0.5.1 read `conkey[1]`/`confkey[1]` only, so a composite pair was skipped in silence |
| `s21_idle_slot_timeout` | 0.8.0, PostgreSQL 18 and later: an inactive slot with `idle_replication_slot_timeout = 1h` gets the date `inactive_since` plus an hour; at `1s` it is about to be invalidated, and a `CHECKPOINT` invalidates it with `invalidation_reason` idle_timeout. 14 to 17 have no such setting and keep the disk-bound row | **yes**: 0.7.3 called this slot "not established", with nothing to invalidate it |
| `s22_connection_peak` | 0.8.0: a role limited to 4 opens three sessions, sampled every minute, which then go; a count now sees 0 of 4, and the finding reports [3](evidence/s22_connection_peak.pg18.txt) of 4 at the peak | **yes**: 0.7.3 counted only the sessions present when it ran |
| `s23_short_span` | 0.9.0: two samples two seconds apart read as [864000](evidence/s23_short_span.pg18.txt) calls a day; no date until the samples span `limit_runway.min_span` (1 day), the row ranks by the share used and says when its first date can come; with a day of history it is projected, and `rate_span` gives the span | **yes**: 0.8.0 dated this "tomorrow" from two seconds of samples, and alerted on it as under a day |
| `s24_key_without_sequence` | 0.9.0: an `int4` key the application numbers, at [2000000000](evidence/s24_key_without_sequence.pg18.txt), read through its primary-key index; an `int8` key far from its limit gives no row. 0.9.1: the later column of a composite key is no finding, and `limit_runway_unwatched()` says it is no counter | **yes**: 0.8.0 only listed these keys as not watched; 0.9.0 gave the composite key's column a "not checked" row |
| `s25_server_counts` | 0.9.0: six physical slots of the default ten: one `replication slots` / `server` row at [60](evidence/s25_server_counts.pg18.txt)% used, apart from the per-slot rows, and a command that doubles the setting and says it needs a restart | **yes**: 0.8.0 had no server-wide slot count |
| `s26_hash_keys` | 0.9.1: a `queryid` hash in a composite unique index and a single-column `bigint` key of hashes, both past half the `bigint` maximum: no finding, and `limit_runway_unwatched()` says why for each; a real `int4` counter at [2097001000](evidence/s26_hash_keys.pg18.txt) is still reported | **yes**: 0.9.0 reported both hash keys near their limit from their first rows, and alerted on them |
| `s27_large_catalog` | 0.9.1: 20,000 tables with an `int4` key, a `text` column (so a TOAST table each), a second index and default lock settings, every reader under a 30 s `statement_timeout`, one key at [2141001000](evidence/s27_large_catalog.pg18.txt) and an identity near its limit: findings, text and the sampler complete, no lock is left, the peak held by the call stays below 400, keys past `limit_runway.key_reads` are one `keys not read` row | **yes**: 0.9.0 failed with "out of shared memory" at a peak of 14,813 locks, losing every kind; the first 0.9.1 build took minutes on the TOAST tables |
| `s28_lock_table` | 0.10.0: a session holding advisory locks for 60% of the shared lock table, sampled by the minute sampler, then a second filling it until the server refuses: a `peak` row naming the holder, and a new connection refused with "out of shared memory" while it is full | no: new in 0.10.0 |
| `s29_notify_queue` | 0.10.0: a listener idle in a transaction and 2000 notifications of 8 kB: the queue's share now, the listener named as a candidate holder, and the queue empty once it is gone | no: new in 0.10.0 |
| `s30_toast_value_estimate` | 0.10.0: 6000 values stored out of line in 18000 chunks: the estimate within 15% of the true count, labelled as an estimate | no: new in 0.10.0 |
| `s31_columns_with_dropped` | 0.10.0: a table with 100 live columns and 1500 dropped ones: `ADD COLUMN` fails, and the finding is `full`; another at 851 of 1600 is `in use` | no: new in 0.10.0 |

**The evidence is identical across the versions except for three scenarios.** `s10_connection_headroom`
differs from 16 on, where `reserved_connections` exists and 14 and 15 hold back
`superuser_reserved_connections` alone (14 and 15 agree, and 16, 17 and 18 agree);
`s12_sequence_behind_data` differs from 17, where the behind-the-data lookup shows an `Index Cond`
(14, 15 and 16 agree, and 17 and 18 agree);
`s28_lock_table` prints the lock table's size, which each major computes from its own formula and
19 from a larger default `max_locks_per_transaction` (14, 15 and 16 agree at 7808; 17 has 7872, 18
8704 and 19 17408). Every other scenario's files are byte-identical across
all six versions, and there are 186 committed files in all: one for each scenario on each of 14,
15, 16, 17, 18 and 19.
**Reproducible**: two consecutive runs on each version gave byte-identical evidence with no masking at
all, because the scenarios print facts and booleans rather than ids,
pids or timestamps. The extension's findings added one: s9's password expiry is set from `now()`, so
`mask.sh` replaces a run-time timestamp (one with fractional seconds) with `<run-time timestamp>`; s5
prints only its PASS lines, since its xid ages vary between runs. 0.2 adds a second rule: a projected date, printed to the minute, depends on
when the run happened, since samples are laid down relative to `now()`, so `mask.sh` replaces a date
with minutes and no seconds with `<date>`; the exact figures are asserted in SQL instead.
