#!/bin/sh
# Once a day at DUMP_HOUR (the container's time), a dump of the database to
# /dumps, keeping the newest DUMP_KEEP. Started by entrypoint.sh.
set -u

hour=${DUMP_HOUR:-1}
keep=${DUMP_KEEP:-7}
db=${POSTGRES_DB:-metrics}

while :; do
    # Sleep until the next DUMP_HOUR:00 (seconds since midnight, each part
    # without its leading zero, which the shell would read as octal).
    set -- $(date '+%H %M %S')
    h=${1#0}; m=${2#0}; s=${3#0}
    wait_s=$(( hour * 3600 - (h * 3600 + m * 60 + s) ))
    [ "$wait_s" -gt 0 ] || wait_s=$((wait_s + 86400))
    sleep "$wait_s"

    file=/dumps/$db-$(date +%Y%m%d-%H%M).dump
    # Custom format: compressed, and pg_restore can restore one table.
    if "${drop:-gosu}" postgres pg_dump -h /var/run/postgresql -Fc -f "$file.part" "$db"; then
        mv "$file.part" "$file"
        echo "timescaledb-sample: dump written: $file"
        # Keep the newest $keep.
        ls -1t /dumps/"$db"-*.dump 2>/dev/null | tail -n +$((keep + 1)) | while read -r old; do
            rm -f "$old"
        done
    else
        rm -f "$file.part"
        echo "timescaledb-sample: DUMP FAILED for $db" >&2
    fi
done
