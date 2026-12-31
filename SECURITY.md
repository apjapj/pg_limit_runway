# Security policy

## Supported versions

| Version | Supported | Why |
|---|---|---|
| 0.10.0 | **yes** | current release, 2026-12-31: the shared lock table, the `NOTIFY` queue, TOAST value IDs and the 1600-column limit, a time budget for slow servers, and the 0.9.1 fixes |
| 0.9.1 | not released on its own; its fixes ship in 0.10.0 | no "out of shared memory" on servers with many thousands of tables, and key columns that are no counter, such as a hash in a composite key, are no longer reported near their limit |
| 0.9.0 | yes, by updating | no projected date from less than a day of samples, and keys without a sequence, relation size and server-wide slot, WAL sender and prepared-transaction counts |
| 0.8.0 | yes, by updating | connection peaks from a minute sampler, and the idle-slot timeout date on PostgreSQL 18 and later |
| 0.7.3 | yes, by updating | first PGXN release, public-tree cleanup and the optional PostgreSQL 19 lock finding |
| 0.7.2 | yes, by updating | changes no SQL over 0.7.0 and aligns the control with the tag |
| 0.6.0 | yes, by updating | adds `limit_runway_unwatched()`, a read-only function |
| 0.5.2, 0.5.1, 0.5.0, 0.4.1, 0.4, 0.3 | yes, by updating | `ALTER EXTENSION pg_limit_runway UPDATE`, one update path per step to 0.8.0 |
| 0.2, 0.2.1, 0.2.2 | yes, by updating | the same chain reaches 0.6.0; 0.2.1 changed no SQL over 0.2 |
| 0.1 | yes, by updating, and it was never tagged | the update path from 0.1 ships, but there is no public 0.1 to install from and no history, so no dates |

Fixes are made on `main` and released as a new version. Released tags are not edited.

## Reporting a vulnerability

**Do not open a public issue.** There are two ways to report privately, and either is fine.

**By e-mail: security@slonik.vip.** This works today, and it keeps working: the
address does not depend on anything about this repository.

**By GitHub:** the **Report a vulnerability** button, on this repository's Security tab, under
Advisories. A report there is a private advisory that only you and the maintainers can see, and you
are credited on it. GitHub offers this on public repositories only, so it appears here once this
repository is public; the e-mail above is the channel that works either way.

Either way, please include the pg_limit_runway version (`SELECT extversion FROM pg_extension WHERE extname =
'pg_limit_runway'`), the PostgreSQL major version, the roles the statements ran as and their grants, and the
smallest set of statements that shows the problem.

You will get an acknowledgement within 7 days. This is a small project maintained in spare time, so
there is no fixed date for a fix; you will be told what is planned, and credited in the CHANGELOG
unless you ask not to be.

## What counts

pg_limit_runway is pure SQL, reads only, and every function and the view run with the **caller's**
rights (`SECURITY INVOKER`; none is `SECURITY DEFINER`), as INSTALL.md explains. So the issues that
matter most are about privilege and about writing:

- a role reading something its grants should hide: a sequence's position without `SELECT` on it, a
  table's keys without `SELECT` on the table, or other sessions without `pg_read_all_stats`;
- anything in the extension writing (it names fixes such as `setval` as text and must never run
  them), waiting on a lock beyond its `lock_timeout`, or running code as another role, for example
  through an unqualified name and `search_path`;
- a role with no grants able to call a function: all are revoked from `PUBLIC` by default.

A limit reported wrongly, or missed, is a bug, not a vulnerability; please open an ordinary issue.
