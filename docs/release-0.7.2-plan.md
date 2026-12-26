# pg_limit_runway 0.7.2 release plan

**Status: proposed. No tag has been created or moved.**

## Why

The remote v0.7.1 tag is at `001157b`; its `pg_limit_runway.control` says `default_version = '0.7.0'`.
The v0.7.2 tag seen in this checkout is local only and also points at the old `78019bb` tree; it must
not be pushed. The release version is 0.7.2, and the tag is created only after this branch is merged
and Piotr approves it.

## Files

- `pg_limit_runway.control`: `default_version = '0.7.2'`.
- `pg_limit_runway--0.7.2.sql`: byte-identical SQL to 0.7.0, with a 0.7.2 header.
- `pg_limit_runway--0.7.0--0.7.2.sql` and `pg_limit_runway--0.7.1--0.7.2.sql`: empty update paths.
- `Makefile` `DATA` and `scenarios/install-extension.sh` `FILES`: list all three new files.
- `scripts/generate-script-route.sh`: add 0.7.0 and 0.7.1 as migration starts.
- Generated `scripts/sql/*`: install, migration, uninstall and SHA256SUMS for 0.7.2.
- `CHANGELOG.md`, `README.md`, `INSTALL.md`, `SECURITY.md`: version and update path.
- `test/05_upgrade.sql`: expected installed version 0.7.2.
- `defects/*.patch`: retarget the reversed defects at the 0.7.2 release script.

## Upgrade paths

The existing chain reaches 0.7.0. A 0.7.0 installation then takes the empty 0.7.0 to 0.7.2 path. Any
0.7.1 installation, if one exists, takes the empty 0.7.1 to 0.7.2 path. Older versions keep the
existing chain to 0.7.0.

## Version check

Ticket #42 requires: tag name and control agree; the install script and an upgrade path from the
previous released version exist; every version string agrees; the tag is on main and CI is green.
This branch can satisfy the repository-side rules. The tag-on-main and CI rule stays unproven until
Piotr creates v0.7.2 after merge; the stale local v0.7.2 must not be pushed.

## Tag command, not run

```bash
git tag -a v0.7.2 -m "pg_limit_runway 0.7.2" <approved-main-sha>
```
