#!/usr/bin/env bash
# ci/replication-job.sh host|container: run the physical-async (P1) topology with limit fixtures.
#
# Host mode expects pg-start to have run already. Container mode starts a private cluster, because
# the test image's default server is not the entry the executor should use. Both modes install
# the checkout, create a sequence, an int4 foreign key, a time partition and a physical replication
# slot on the entry server, then run ci/replication.sh as postgres. The standby probe checks the
# replicated catalog findings; the primary check confirms the slot that must not be visible there.
#
# The scenario and its pinned definition are defaults here; they can be overridden with repository
# variables without editing this file. REPLICATION_FORGE_URL and REPLICATION_READ_TOKEN come from the
# workflow and are never written anywhere.
set -euo pipefail
mode=${1:?usage: replication-job.sh host|container}
cd "$(dirname "$0")/.."

export PGUSER=postgres
export PGDATABASE=postgres
export PATH="$(pg_config --bindir):$PATH"

case "$mode" in
    host)
        # pg-start has already started the entry server; use its default socket and port.
        # The base backup is a replication connection, which the runner image's stock pg_hba.conf
        # does not allow over the local socket. Add only that line, then reload; the entry server
        # itself is the job's and is discarded with the job.
        hba=$(runuser -u postgres -- psql -X -tA -d postgres -c "SHOW hba_file")
        if ! grep -qE '^[[:space:]]*local[[:space:]]+replication[[:space:]]' "$hba"; then
            printf '\n# replication CI: base backup over the local socket\nlocal replication all trust\n' >> "$hba"
            runuser -u postgres -- psql -X -tA -d postgres -c "SELECT pg_reload_conf()" >/dev/null
        fi
        # The runner image keeps pg_hba.conf outside PGDATA, so pg_basebackup would not copy it and
        # the standby would refuse to start. Put the same file in PGDATA; the primary ignores it,
        # and the base backup carries it to the standby.
        data=$(runuser -u postgres -- psql -X -tA -d postgres -c "SHOW data_directory")
        if [ "$hba" != "$data/pg_hba.conf" ]; then
            cp "$hba" "$data/pg_hba.conf"
            chown postgres:postgres "$data/pg_hba.conf"
            chmod 600 "$data/pg_hba.conf"
        fi
        # The runner image starts the entry with max_prepared_transactions above zero, but keeps
        # that in a config file outside PGDATA. The standby must not start with a lower value, so
        # put the primary's value in the PGDATA copy the base backup carries.
        mpt=$(runuser -u postgres -- psql -X -tA -d postgres -c "SHOW max_prepared_transactions")
        printf '\nmax_prepared_transactions = %s\n' "$mpt" >> "$data/postgresql.conf"
        ;;
    container)
        base=$(mktemp -d /tmp/pg_limit_runway-replication.XXXXXX)
        chown postgres:postgres "$base"
        mkdir "$base/socket"
        chown postgres:postgres "$base/socket"
        runuser -u postgres -- initdb -D "$base/data" -A trust --no-locale >/dev/null
        cat >> "$base/data/postgresql.conf" <<CONF
listen_addresses = 'localhost'
port = 55432
unix_socket_directories = '$base/socket'
CONF
        runuser -u postgres -- pg_ctl -D "$base/data" -l "$base/server.log" \
            -w -t 60 start >/dev/null
        export PGHOST="$base/socket"
        export PGPORT=55432
        ;;
    *)
        echo "replication-job: mode must be host or container, not '$mode'" >&2
        exit 2
        ;;
esac

make install
runuser -u postgres --preserve-environment -- psql -X -v ON_ERROR_STOP=1 -d postgres \
    -c "CREATE EXTENSION IF NOT EXISTS pg_limit_runway"
runuser -u postgres --preserve-environment -- psql -X -v ON_ERROR_STOP=1 -d postgres <<'SQL'
CREATE TABLE public.limit_runway_replication_parent (id bigserial PRIMARY KEY);
CREATE TABLE public.limit_runway_replication_child (
    id integer PRIMARY KEY,
    pid integer REFERENCES public.limit_runway_replication_parent (id)
);
INSERT INTO public.limit_runway_replication_parent VALUES (1), (2);
INSERT INTO public.limit_runway_replication_child VALUES (1, 1), (2, 2);

CREATE TABLE public.limit_runway_replication_seq (
    id serial PRIMARY KEY,
    v integer
);
INSERT INTO public.limit_runway_replication_seq (v) VALUES (1), (2), (3);

CREATE TABLE public.limit_runway_replication_part (
    created_at date NOT NULL
) PARTITION BY RANGE (created_at);
CREATE TABLE public.limit_runway_replication_part_p1
    PARTITION OF public.limit_runway_replication_part
    FOR VALUES FROM ('2026-01-01') TO ('2026-12-01');

SELECT pg_create_physical_replication_slot('limit_runway_probe_slot')
 WHERE NOT EXISTS (
       SELECT 1 FROM pg_replication_slots WHERE slot_name = 'limit_runway_probe_slot'
 );
SQL

install -d -o postgres -g postgres build/replication

export REPLICATION_SCENARIO=physical-async
export REPLICATION_TOPOLOGY_REPO="${REPLICATION_TOPOLOGY_REPO:-}"
export REPLICATION_TOPOLOGY_PATH="${REPLICATION_TOPOLOGY_PATH:-}"
export REPLICATION_TOPOLOGY_REF="${REPLICATION_TOPOLOGY_REF:-eb211ab2b8539f0fdb8af73106d395bc06a867fd}"
export REPLICATION_DEFINITION_SHA256="${REPLICATION_DEFINITION_SHA256:-5ffc4545aea15aaa6666d1795db598ae10f5b34b7957b50338ad70c5d2aa5900}"
export REPLICATION_PLACEMENT="${REPLICATION_PLACEMENT:-shared}"
export REPLICATION_OUT="${REPLICATION_OUT:-build/replication}"
export REPLICATION_PROBE="${REPLICATION_PROBE:-ci/replication-standby.sql}"

if ! runuser -u postgres --preserve-environment -- ./ci/replication.sh 2>&1 | tee build/replication/run.log; then
    echo "replication-job: the topology or its probe failed" >&2
    exit 1
fi

slot=$(runuser -u postgres -- psql -X -tA -d postgres -c \
    "SELECT count(*) FROM pg_replication_slots WHERE slot_name = 'limit_runway_probe_slot'")
[ "$slot" -eq 1 ] || { echo "replication-job: the primary slot is missing after the run" >&2; exit 1; }
echo "primary slot ok: 1 primary-only slot present"
