# Changelog

Changes to this baseline, newest first. Each version is a tag (`vX.Y.Z`). TeamHardened pins one of them; its own [CHANGELOG 🡽](https://codefloe.com/TeamHardened/TeamHardened/src/branch/master/CHANGELOG.md) says when it moves to a newer one and what that changes on its hosts.

## v1.0.1 (2026-12-20)

- The reader's password comes from the vault (`vault_timescaledb_reader_password`), like the writer's, so the monitoring server's Grafana can use it: README.md, "Grafana", shows the setting that adds the database to Grafana. On a host that generated it, list the new entry and run the playbook: the database takes the new password at its restart (`setup.sql` sets it on every start).

## v1.0.0 (2026-12-20)

- First version: TimescaleDB on PostgreSQL 18 with a `writer` that may only insert and a read-only `reader`, the superuser confined to its container, the tables for network probes, SNMP values and traps and LoRaWAN readings as hypertables with retention and compression policies, and a daily dump for backups.
