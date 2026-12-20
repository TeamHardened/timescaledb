#!/bin/sh
# The database's entrypoint: the image's own, then setup.sql on every start,
# then a daily dump for the backups. PostgreSQL runs as a child of this
# script, which passes the stop signal on to it.
set -eu

share=/usr/local/share/timescaledb-sample
ready=/tmp/setup-done
rm -f "$ready"

docker-entrypoint.sh "$@" &
pg=$!
# The image drops privileges with gosu (su-exec in older images).
if command -v gosu >/dev/null; then drop=gosu; else drop=su-exec; fi
export drop
as_postgres() { "$drop" postgres "$@"; }
# PostgreSQL runs as the postgres user, and this script as root without
# CAP_KILL (cap_drop: ALL), which may not signal another user's process:
# check it through /proc, and signal it as postgres.
running() { [ -d "/proc/$pg" ]; }
# Stop: PostgreSQL's fast shutdown, whichever signal arrives, then exit
# with its status.
stop() { as_postgres kill -INT "$pg" 2>/dev/null || true; wait "$pg"; exit $?; }
trap stop INT TERM
sql() { as_postgres psql -X -q -v ON_ERROR_STOP=1 -h /var/run/postgresql -d "${POSTGRES_DB:-metrics}" "$@"; }

# The image starts a temporary server (no network) to create the database
# on the first start, then the real one: wait for the real one, which
# listens on the network.
until [ "$(as_postgres psql -X -qtA -h /var/run/postgresql -d postgres \
        -c 'show listen_addresses' 2>/dev/null || true)" = '*' ]; do
    running || { wait "$pg"; exit $?; }
    sleep 1
done

# A new TimescaleDB in the image: move the database's extension to it.
# This must be the first command of its session.
sql -c 'ALTER EXTENSION timescaledb UPDATE'
sql -v retention_days="${RETENTION_DAYS:-365}" \
    -v compress_after_days="${COMPRESS_AFTER_DAYS:-7}" \
    -f "$share/setup.sql"
touch "$ready"
echo "timescaledb-sample: setup applied (retention ${RETENTION_DAYS:-365} days, compressed after ${COMPRESS_AFTER_DAYS:-7})"

# The daily dump: pg_dump writes a consistent copy while the database runs,
# which the host's backups then copy as a file (a copy of the data
# directory itself, taken while it changes, may not restore).
dumper=
if [ -d /dumps ]; then
    chown postgres:postgres /dumps
    "$share/dump.sh" &
    dumper=$!
else
    echo "timescaledb-sample: WARNING: no /dumps volume, so no daily dumps for the backups" >&2
fi
trap '[ -z "$dumper" ] || kill "$dumper" 2>/dev/null || true; stop' INT TERM

# Wait for PostgreSQL in short sleeps, not with `wait`: BusyBox's sh runs a
# trap only once the command it is in returns, and its `wait` does not
# return for a signal, so a stop would hang until the engine kills it.
while running; do sleep 1; done
wait "$pg"
