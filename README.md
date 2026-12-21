<h1 align="center">TimescaleDB</h1>

<p align="center">A hardened time-series database for measurements, with one role that writes and one that reads</p>

<p align="center">
  <a href="#prerequisites">Prerequisites</a> ·
  <a href="#install">Install</a> ·
  <a href="#settings">Settings</a> ·
  <a href="#files">Files</a> ·
  <a href="#backups">Backups</a> ·
  <a href="#validation">Validation</a>
</p>

[TimescaleDB 🡽](https://www.tigerdata.com/docs/) is PostgreSQL with an extension for measurements over time. This sample keeps what a monitoring flow measures (pings, TCP and DNS checks, SNMP polls and traps, LoRaWAN sensor readings) for [Grafana 🡽](https://grafana.com/docs/grafana/latest/datasources/postgres/) to chart. It is the database of the [Node-RED sample 🡽](https://codefloe.com/TeamHardened/node-red), and runs beside it or on a separate server, such as the monitoring server where Grafana already runs.

A database for monitoring data is often left wide open on a LAN: one superuser for everything, its password in the Compose file, and no limit on how much it keeps. Here the flows insert and nothing more, Grafana reads and nothing more, the superuser can't log in from outside its container at all, and old data is dropped on a schedule.

> **About this repository.** A hardened baseline for TimescaleDB, usable on its own on any host with Docker or Podman. It is one of the samples of [TeamHardened 🡽](https://codefloe.com/TeamHardened/TeamHardened), which runs it as a rootless project in an account of its own, with firewall rules for that account and updates that roll back on failure; nothing here needs it. Versions are tagged (`v1.0.0`, …) and listed in [CHANGELOG.md](CHANGELOG.md).

## At a glance

| Fact | Value |
|---|---|
| Image | `timescale/timescaledb:latest-pg18` (TimescaleDB Community edition, PostgreSQL 18) |
| Database | `metrics`, tables in schema `data` |
| Roles | `writer` (insert), `reader` (select, read-only, 60-second queries) |
| Port | `127.0.0.1:5432`, reached through links |
| Keeps | 365 days, compressed after 7 (`.env`) |

## Prerequisites

- A host TeamHardened provisions, with `container_platform: podman` (the default) or `docker`. Or any Docker or Podman host ([elsewhere](#running-it-elsewhere)).
- About 1 GB of memory for the database, and disk for what you keep: a few hundred bytes per measurement before compression, a tenth of that after.

## Install

### With TeamHardened, beside the projects that use it

Add the database to `projects` in your deployment's `settings.yml`, and the project that writes beside it:

```yaml
projects:
  - name: timescaledb
    repo: https://codefloe.com/TeamHardened/timescaledb.git   # this repository, cloned on the host
    secrets:
      - db_password                    # generated on the host
      - { name: writer_password, var: vault_timescaledb_writer_password }
      - { name: reader_password, var: vault_timescaledb_reader_password }
  - name: node-red
    connects_to:
      - { project: timescaledb, port: 5432 }
    secrets:
      - { name: db_password, var: vault_timescaledb_writer_password }
```

The host generates the superuser's password ([generated secrets 🡽](https://codefloe.com/TeamHardened/TeamHardened/src/branch/master/roles/projects/README.md#generated-secrets)). A generated password belongs to its own project alone, so the writer's, which Node-RED needs too, and the reader's, which Grafana needs, come from the vault, each the same variable wherever it is used ([secrets from the vault 🡽](https://codefloe.com/TeamHardened/TeamHardened/src/branch/master/roles/projects/README.md#secrets-from-the-vault)):

```sh
ansible-vault edit inventories/<deployment>/group_vars/all/secrets.yml
#   vault_timescaledb_writer_password: "<openssl rand -hex 20>"
#   vault_timescaledb_reader_password: "<openssl rand -hex 20>"
```

The database needs no `egress_ports`: it calls nothing outside. A project that writes or reads links to it: a link is how one project reaches another's loopback port, and the firewall lets the linked projects alone through ([links 🡽](https://codefloe.com/TeamHardened/TeamHardened/src/branch/master/roles/projects/README.md#links-between-projects)).

### On another host, such as the monitoring server

Grafana already runs on the monitoring server, so the database can live there too and Grafana reads it on that host. The entries stay the same, each on its own host; the projects that write link to it across the VPN:

```yaml
  - name: node-red
    connects_to:
      - { project: timescaledb, port: 5432, host: mon1 }   # the inventory name of the database's host
```

That needs WireGuard or Tailscale between the hosts; the link travels inside it, and on `mon1` the firewall admits the linked host's VPN address to the port and nothing else ([links to another host 🡽](https://codefloe.com/TeamHardened/TeamHardened/src/branch/master/roles/projects/README.md#links-to-another-host-over-the-vpn)).

### Grafana

The monitoring server's Grafana charts the database once it is listed in `monitoring_grafana_postgres_sources`, in `settings.yml`, with the reader's role and its vault variable ([more databases for Grafana 🡽](https://codefloe.com/TeamHardened/TeamHardened/src/branch/master/roles/monitoring_server/README.md#more-databases-for-grafana)):

```yaml
monitoring_grafana_postgres_sources:
  - name: Network and sensors
    project: timescaledb
    host: mon1                         # leave it out when Grafana runs on the database's host
    database: metrics
    user: reader
    password_var: vault_timescaledb_reader_password
```

The run links Grafana to the database, as the projects above are, and adds a data source that can't be changed in Grafana's web interface. In a panel, choose the source, switch the query editor to *Code*, and query the tables in schema `data`, for example a target's round-trip time:

```sql
SELECT time_bucket('1 minute', time) AS time, avg(rtt_ms) AS rtt
FROM data.probes
WHERE target = 'gateway' AND $__timeFilter(time)
GROUP BY 1 ORDER BY 1
```

## Settings

In a `.env` file beside the Compose file (on a TeamHardened host, through your fork):

| Setting | Default | What it does |
|---|---|---|
| `RETENTION_DAYS` | 365 | Measurements older than this are dropped, a day's chunk at a time. Without a limit a monitoring database grows until the disk is full. |
| `COMPRESS_AFTER_DAYS` | 7 | Older chunks are compressed into columns, typically to a tenth of their size; they stay readable, and writing into them is slower. |
| `DUMP_HOUR` | 1 | The hour (container's time) of the daily dump ([backups](#backups)). |
| `DUMP_KEEP` | 7 | How many daily dumps stay. |

A change takes effect at the next restart: [db/setup.sql](db/setup.sql) replaces the policies each time.

## Files

- `docker-compose.yml` – the database, with only the privileges it needs.
- `db/entrypoint.sh` – starts the image's own entrypoint, applies `setup.sql`, runs the daily dump, and passes the stop signal on.
- `db/setup.sql` – the roles and their passwords, the tables, their policies and grants; applied on every start.
- `db/pg_hba.conf` – who may log in, from where, and how.
- `db/dump.sh` – the daily dump.
- `db/healthcheck.sh` – healthy once `setup.sql` has applied and PostgreSQL accepts connections.
- `.gitignore` – keeps the password files of a run elsewhere out of Git.

### What is hardened, and why

| Where | What | What it stops |
|---|---|---|
| [db/pg_hba.conf](db/pg_hba.conf) | the superuser only through the socket inside the container | a stolen or guessed superuser password opening the database from the network |
| [db/pg_hba.conf](db/pg_hba.conf) | `writer` and `reader` to the `metrics` database only, with SCRAM | a password sent in clear or replayed; a login to any other database |
| [db/setup.sql](db/setup.sql) | `writer` may only insert, `reader` may only select | a compromised flow reading or deleting the history; a dashboard changing data |
| [db/setup.sql](db/setup.sql) | `reader` read-only, each query ended after 60 seconds | Grafana runs any SQL a dashboard holds: a runaway or hostile query tying up the database |
| [db/setup.sql](db/setup.sql) | the passwords set from the secrets on every start | a replaced secret that the database never learns |
| [db/setup.sql](db/setup.sql) | retention and compression policies | the disk filling up, and every other project on the host stopping with it |
| [docker-compose.yml](docker-compose.yml) | every capability dropped except the five the entrypoint needs; the image read-only | an attacker inside the container using privileges it never needed, or replacing its programs |
| [docker-compose.yml](docker-compose.yml) | memory and process limits | one heavy query starving the host's other projects |
| [docker-compose.yml](docker-compose.yml) | every connection and failed login logged; no telemetry | guessing going unseen; data about your use leaving the host |
| [docker-compose.yml](docker-compose.yml) | published on `127.0.0.1` only | the database open to the LAN or the internet |

### How it fits together

- **The data** is in the volume `db_data`, in hypertables: TimescaleDB stores each table in chunks of time, so dropping a day is deleting a chunk, not millions of rows.
- **The tables** are in schema `data`: `probes` (pings, TCP and DNS checks, traceroutes), `snmp_values` (polled values), `snmp_traps` (traps and informs) and `lorawan_uplinks` (decoded sensor readings). Each has a `time` column and an index for the usual query, one target over time.
- **`setup.sql` runs on every start,** after PostgreSQL is up: it creates what is missing, sets the passwords from the secrets, and replaces the policies. The health check passes only after it, so an update that can't apply it is rolled back.
- **A new TimescaleDB** arrives with a new `latest-pg18` image. The image keeps the previous versions' libraries, and the entrypoint moves the database's extension to the new one (`ALTER EXTENSION timescaledb UPDATE`).

## Backups

A copy of the data directory taken while the database writes may not restore. So the database dumps itself once a day, with `pg_dump`, into the volume `dumps`, a consistent copy that the host's backups then copy as a file ([backups 🡽](https://codefloe.com/TeamHardened/TeamHardened/src/branch/master/roles/backup/README.md#running-data-and-consistency)). Schedule the backup after `DUMP_HOUR`.

To restore a dump, over the current database or into a new one (TimescaleDB needs its two restore calls around `pg_restore`; `--clean` replaces the tables `setup.sql` made), as the project's account:

```sh
podman exec -it timescaledb-db-1 sh
gosu postgres psql -d metrics -c 'SELECT timescaledb_pre_restore();'
gosu postgres pg_restore -d metrics --no-owner --clean --if-exists /dumps/metrics-20270101-0100.dump
gosu postgres psql -d metrics -c 'SELECT timescaledb_post_restore();'
```

then restart the project, so `setup.sql` sets the grants and passwords again. A dump from a backup goes into the `dumps` volume first, owned by `postgres` inside the container. `pg_dump` warns about circular foreign keys in TimescaleDB's own catalogue; the restore calls above handle them.

## A new PostgreSQL version

The image's tag fixes PostgreSQL's major version (18), because a new major version can't read the old one's data directory. To move to a later one, dump, change the tag in your fork, start with an empty `db_data` volume, and restore the dump as above.

## Running it elsewhere

```sh
for f in db writer reader; do openssl rand -hex 20 > ${f}_password.txt; done
docker compose up -d
```

The files' names are in `.gitignore`. Connect with `psql -h 127.0.0.1 -U writer -d metrics`.

## Validation

On the host, `sudo project-logs timescaledb` shows `timescaledb-sample: setup applied` after each start, and each connection with its role. As the project's account, `podman exec timescaledb-db-1 gosu postgres psql -d metrics -c 'SELECT hypertable_name, proc_name FROM timescaledb_information.jobs'` lists a compression and a retention policy for each table.
