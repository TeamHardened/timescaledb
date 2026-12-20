#!/bin/sh
# Healthy once entrypoint.sh has applied setup.sql and PostgreSQL accepts
# connections. Read from PostgreSQL's own status file (its last line says
# "ready"), not by connecting: a connection every 15 seconds would fill the
# log, which records each one (log_connections).
[ -f /tmp/setup-done ] && tail -n 1 "${PGDATA:-/var/lib/postgresql/18/docker}/postmaster.pid" | grep -q '^ready'
