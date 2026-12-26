# pg_limit_runway 0.7.3 release notes

0.7.3 is the first PGXN release. It adds one optional PostgreSQL 19 finding and the public-tree
cleanup. The 0.7.2 to 0.7.3 update path replaces the body of `limit_runway_findings()`; no row type,
view or grant changes. GitHub has v0.7.0 and v0.7.1 but no v0.7.2 tag; the 0.7.2 scripts and update
paths are included in 0.7.3.

## Install

```sql
CREATE EXTENSION pg_limit_runway;
```

The archive is `pg_limit_runway-0.7.3.zip`; its SHA-256 is recorded in the release report after the
dry-run preparation.

## Upgrade

```sql
ALTER EXTENSION pg_limit_runway UPDATE TO '0.7.3';
```

The 0.7.2 to 0.7.3 script is one `CREATE OR REPLACE FUNCTION`, so existing grants stay. Installations
on 0.7.0 or 0.7.1 use the existing paths to 0.7.2 and then the 0.7.3 step.

## What changed

- PostgreSQL 19 lock statistics: on 19 or later `limit_runway_findings()` reads `pg_stat_lock` and
  adds a `locks` / `server` finding with `state = 'fast-path overflow'` when `fastpath_exceeded` is
  non-zero since `stats_reset`. It names `max_locks_per_transaction` as the lever, has no automatic
  command and does not notify. PostgreSQL 14 to 18 never read the view; their findings are unchanged.
- Public-tree cleanup: private runner labels, private harness names, private image locations and the
  internal topology repository are not named. CI labels and image locations come from repository
  variables.
- PostgreSQL 19.0 replaces the 19rc1 pre-release in the CI and local matrices.
- A release route builds and checks the PGXN archive without publishing it. The archive keeps the
  executable bit on scripts, so `./scenarios/run.sh` runs from the unpacked archive.
- The PGXN maintainer is Piotr Adamiak <maintainer@slonik.vip>.
- INSTALL.md documents the alerter grants and the monitoring role's
  `limit_runway_command_row()`/`limit_runway_urgency()` grants; a prune-only role needs `SELECT` on
  the history beside `DELETE`.
- The security and conduct files use project-domain contact addresses.

## Verification

- Full pgTAP suite on PostgreSQL 14, 15, 16, 17, 18 and 19.0, including `test/07_lock_stats.sql`
  (the forced fast-path overflow on 19, no lock row on 14 to 18).
- Replication topology on PostgreSQL 14 to 19.0.
- Upgrade paths from every installable released version on 14 and 19.0; the 0.7.2 to 0.7.3 step
  installs the new function body.
- Archive install, `CREATE EXTENSION`, query and `DROP EXTENSION` on 14 and 19.0.
