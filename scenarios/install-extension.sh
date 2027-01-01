#!/usr/bin/env bash
# scenarios/install-extension.sh <container>...: copy pg_limit_runway into scenario containers.
#
# Follows the rule in pg_lock_tree's CONTRIBUTING.md for hand copies into a container, because these
# containers have no source mount and no make: an explicit file list, never a glob; the destination
# file named, never a directory; the inner $(pg_config ...) quoted so it expands in the container; and
# an md5 of every destination compared with its source, a mismatch being a failed install.
set -euo pipefail
cd "$(dirname "$0")/.."
FILES="pg_limit_runway.control pg_limit_runway--0.1.sql pg_limit_runway--0.2.sql pg_limit_runway--0.2.1.sql pg_limit_runway--0.2.2.sql pg_limit_runway--0.3.0.sql pg_limit_runway--0.4.0.sql pg_limit_runway--0.4.1.sql pg_limit_runway--0.1--0.2.sql pg_limit_runway--0.2--0.2.1.sql pg_limit_runway--0.2.1--0.2.2.sql pg_limit_runway--0.2.2--0.3.0.sql pg_limit_runway--0.3.0--0.4.0.sql pg_limit_runway--0.4.0--0.4.1.sql pg_limit_runway--0.5.0.sql pg_limit_runway--0.4.1--0.5.0.sql pg_limit_runway--0.5.1.sql pg_limit_runway--0.5.0--0.5.1.sql pg_limit_runway--0.5.2.sql pg_limit_runway--0.5.1--0.5.2.sql pg_limit_runway--0.6.0.sql pg_limit_runway--0.5.2--0.6.0.sql pg_limit_runway--0.7.0.sql pg_limit_runway--0.6.0--0.7.0.sql pg_limit_runway--0.7.2.sql pg_limit_runway--0.7.0--0.7.2.sql pg_limit_runway--0.7.1--0.7.2.sql pg_limit_runway--0.7.3.sql pg_limit_runway--0.7.2--0.7.3.sql pg_limit_runway--0.8.0.sql pg_limit_runway--0.7.3--0.8.0.sql pg_limit_runway--0.9.0.sql pg_limit_runway--0.8.0--0.9.0.sql pg_limit_runway--0.9.1.sql pg_limit_runway--0.9.0--0.9.1.sql pg_limit_runway--0.10.0.sql pg_limit_runway--0.9.1--0.10.0.sql"
for c in "$@"; do
    for f in $FILES; do
        want=$(md5sum "$f" | cut -d' ' -f1)
        docker cp "$f" "$c:/tmp/install-$f"
        docker exec -u root "$c" sh -c "cp /tmp/install-$f \"\$(pg_config --sharedir)/extension/$f\""
        got=$(docker exec "$c" sh -c "md5sum \"\$(pg_config --sharedir)/extension/$f\"" | cut -d' ' -f1)
        if [ "$got" != "$want" ]; then echo "  MISMATCH $c $f"; exit 1; fi
    done
    echo "  installed into $c, md5 verified: $FILES"
done
