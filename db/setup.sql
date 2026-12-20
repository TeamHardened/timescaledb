-- Applied by entrypoint.sh on every start, as the superuser: each statement
-- leaves the database as it should be, however often it runs. Variables:
-- retention_days, compress_after_days (from .env).

-- Only warnings and errors in the log, not a notice for each policy that
-- is replaced.
SET client_min_messages = warning;
-- Nor the result of each SELECT below: errors still reach the log.
\o /dev/null

-- The passwords, read from the secret files here (not passed on a command
-- line), and quoted by :'...' below whatever characters they hold.
\set writer_pw `cat /run/secrets/writer_password`
\set reader_pw `cat /run/secrets/reader_password`

-- -----------------------------------------------------------------------------
-- Roles: one that inserts, one that reads. Neither owns anything, so neither
-- can change a table, a grant or a policy.
-- -----------------------------------------------------------------------------
SELECT 'CREATE ROLE writer' WHERE NOT EXISTS (SELECT FROM pg_roles WHERE rolname = 'writer') \gexec
SELECT 'CREATE ROLE reader' WHERE NOT EXISTS (SELECT FROM pg_roles WHERE rolname = 'reader') \gexec
-- The password from the secret each start: a replaced secret takes effect
-- at the next restart.
ALTER ROLE writer WITH LOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION
    CONNECTION LIMIT 20 PASSWORD :'writer_pw';
ALTER ROLE reader WITH LOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION
    CONNECTION LIMIT 20 PASSWORD :'reader_pw';
-- Grafana runs whatever SQL a dashboard holds: the reader cannot write even
-- where a grant would allow it, and a runaway query ends after 60 seconds.
ALTER ROLE reader SET default_transaction_read_only = on;
ALTER ROLE reader SET statement_timeout = '60s';
\unset writer_pw
\unset reader_pw

-- Only these two may connect, and nobody may create anything in public.
REVOKE ALL ON DATABASE metrics FROM PUBLIC;
GRANT CONNECT ON DATABASE metrics TO writer, reader;
REVOKE CREATE ON SCHEMA public FROM PUBLIC;

-- -----------------------------------------------------------------------------
-- The measurements, in schema data. Each table is a hypertable: TimescaleDB
-- splits it into chunks by time, so old data is dropped a chunk at a time
-- (retention) and compressed per chunk (columnstore).
-- -----------------------------------------------------------------------------
CREATE SCHEMA IF NOT EXISTS data;

-- A reachability check: a ping (kind ping), a TCP connection (tcp), a DNS
-- lookup (dns) or a traceroute (traceroute), one row per check.
CREATE TABLE IF NOT EXISTS data.probes (
    time        timestamptz      NOT NULL,
    target      text             NOT NULL,   -- address or name checked
    kind        text             NOT NULL,   -- ping | tcp | dns | traceroute
    segment     text,                        -- the LAN segment or WAN it belongs to
    ok          boolean          NOT NULL,
    rtt_ms      double precision,            -- round trip, when it answered
    loss_pct    real,                        -- packets lost, for a ping of several
    detail      jsonb                        -- anything else (hops, port, answer)
);

-- An SNMP poll: one row per value read.
CREATE TABLE IF NOT EXISTS data.snmp_values (
    time        timestamptz      NOT NULL,
    device      text             NOT NULL,   -- the device polled (address or name)
    oid         text             NOT NULL,   -- numeric OID
    name        text,                        -- what it is (ifOperStatus.3)
    value_num   double precision,            -- a counter, gauge or status
    value_text  text                         -- a string
);

-- An SNMP trap or inform, as snmptrapd received it.
CREATE TABLE IF NOT EXISTS data.snmp_traps (
    time        timestamptz      NOT NULL,
    source      inet             NOT NULL,   -- the sender's address
    trap_oid    text             NOT NULL,   -- snmpTrapOID
    varbinds    jsonb                        -- the values it carried
);

-- A LoRaWAN uplink, decoded by its device profile's codec in ChirpStack.
CREATE TABLE IF NOT EXISTS data.lorawan_uplinks (
    time        timestamptz      NOT NULL,
    dev_eui     text             NOT NULL,
    device_name text,
    application text,
    f_cnt       integer,
    f_port      integer,
    rssi        integer,                     -- the best gateway's
    snr         real,
    gateways    integer,                     -- how many gateways heard it
    object      jsonb                        -- the decoded reading
);

SELECT create_hypertable('data.probes',          by_range('time'), if_not_exists => true);
SELECT create_hypertable('data.snmp_values',     by_range('time'), if_not_exists => true);
SELECT create_hypertable('data.snmp_traps',      by_range('time'), if_not_exists => true);
SELECT create_hypertable('data.lorawan_uplinks', by_range('time'), if_not_exists => true);

CREATE INDEX IF NOT EXISTS probes_target_time       ON data.probes (target, time DESC);
CREATE INDEX IF NOT EXISTS snmp_values_device_time  ON data.snmp_values (device, oid, time DESC);
CREATE INDEX IF NOT EXISTS snmp_traps_source_time   ON data.snmp_traps (source, time DESC);
CREATE INDEX IF NOT EXISTS lorawan_uplinks_dev_time ON data.lorawan_uplinks (dev_eui, time DESC);

-- -----------------------------------------------------------------------------
-- Compression and retention. Policies are replaced each start, so a changed
-- RETENTION_DAYS or COMPRESS_AFTER_DAYS takes effect at the next restart.
-- Without retention a monitoring database grows until the disk is full.
-- -----------------------------------------------------------------------------
ALTER TABLE data.probes          SET (timescaledb.enable_columnstore, timescaledb.segmentby = 'target');
ALTER TABLE data.snmp_values     SET (timescaledb.enable_columnstore, timescaledb.segmentby = 'device, oid');
ALTER TABLE data.snmp_traps      SET (timescaledb.enable_columnstore, timescaledb.segmentby = 'source');
ALTER TABLE data.lorawan_uplinks SET (timescaledb.enable_columnstore, timescaledb.segmentby = 'dev_eui');

CALL remove_columnstore_policy('data.probes', if_exists => true);
CALL remove_columnstore_policy('data.snmp_values', if_exists => true);
CALL remove_columnstore_policy('data.snmp_traps', if_exists => true);
CALL remove_columnstore_policy('data.lorawan_uplinks', if_exists => true);
CALL add_columnstore_policy('data.probes',          after => make_interval(days => :compress_after_days));
CALL add_columnstore_policy('data.snmp_values',     after => make_interval(days => :compress_after_days));
CALL add_columnstore_policy('data.snmp_traps',      after => make_interval(days => :compress_after_days));
CALL add_columnstore_policy('data.lorawan_uplinks', after => make_interval(days => :compress_after_days));

SELECT remove_retention_policy('data.probes',          if_exists => true);
SELECT remove_retention_policy('data.snmp_values',     if_exists => true);
SELECT remove_retention_policy('data.snmp_traps',      if_exists => true);
SELECT remove_retention_policy('data.lorawan_uplinks', if_exists => true);
SELECT add_retention_policy('data.probes',          drop_after => make_interval(days => :retention_days));
SELECT add_retention_policy('data.snmp_values',     drop_after => make_interval(days => :retention_days));
SELECT add_retention_policy('data.snmp_traps',      drop_after => make_interval(days => :retention_days));
SELECT add_retention_policy('data.lorawan_uplinks', drop_after => make_interval(days => :retention_days));

-- -----------------------------------------------------------------------------
-- Grants: the writer inserts, the reader selects, in schema data only.
-- -----------------------------------------------------------------------------
REVOKE ALL ON SCHEMA data FROM PUBLIC;
GRANT USAGE ON SCHEMA data TO writer, reader;
REVOKE ALL ON ALL TABLES IN SCHEMA data FROM writer, reader;
GRANT INSERT ON ALL TABLES IN SCHEMA data TO writer;
GRANT SELECT ON ALL TABLES IN SCHEMA data TO reader;
