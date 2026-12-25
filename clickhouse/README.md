# clickhouse

Single-node ClickHouse on the external network `devops-net`: analytics store for `../metabase` and a CDC destination
for `../peerdb`.

| Service | Image built from | Host ports (loopback) | On `devops-net` |
|---|---|---|---|
| `clickhouse` | `public.ecr.aws/docker/library/clickhouse:26.8.61.11` (Docker official image, LTS) | `8123` HTTP, `9000` native | `clickhouse:8123`, `clickhouse:9000` |

```
compose.yml               service, network, volume, secret, limits, healthcheck
.env.example              every setting (no secrets)
config/server.xml         server overrides, baked into the image
config/users.xml          the admin user; upstream's passwordless `default` user is removed
image/                    dockerfile, entrypoint, healthcheck
scripts/init.sh           first-time setup: .env + admin password
scripts/client.sh         clickhouse-client as admin
```

## Setup

```bash
docker network create devops-net       # if it does not exist yet
scripts/init.sh                          # .env and secrets/ch_admin_password (never overwrites)
docker compose build
docker compose up -d --wait
scripts/client.sh --query "SELECT version()"
```

**A host that already runs the previous `docker-compose.yml` (24.8):** read "Moving from the old compose file" first.

## Users

`admin` (password: `secrets/ch_admin_password`) is for operators. Give every application its own user. Run
`scripts/client.sh` and type, with your own passwords:

```sql
CREATE DATABASE analytics;

-- Metabase: read only
CREATE USER metabase IDENTIFIED WITH sha256_password BY '...' SETTINGS readonly = 2;
GRANT SELECT ON analytics.* TO metabase;

-- PeerDB: creates and loads the destination tables
CREATE USER peerdb IDENTIFIED WITH sha256_password BY '...';
GRANT SELECT, INSERT, CREATE TABLE, ALTER TABLE, DROP TABLE, TRUNCATE ON analytics.* TO peerdb;
```

- Metabase: add a ClickHouse database, host `clickhouse`, port `8123`, no SSL.
- PeerDB: add a ClickHouse peer, host `clickhouse`, port `9000`, TLS disabled. It also needs an S3/GCS staging bucket
  that both PeerDB and ClickHouse can reach (`../peerdb/README.md`, "ClickHouse staging"). The PeerDB grants above are a
  starting point and have not been tested with a mirror.

These users are stored in the `ch_data` volume and survive restarts.

Rotating the admin password: replace the content of `secrets/ch_admin_password` (at least 16 characters, mode 0444),
then `docker compose up -d --force-recreate`.

## Differences from upstream

- Runs as uid 101 with a read-only root filesystem and no capabilities.
- The MySQL (9004), PostgreSQL (9005) and interserver (9009) ports are off, and so are crash reports to
  `crash.clickhouse.com`.
- Users without a password or with a plaintext password cannot be created.
- Profiling log tables (`trace_log`, `text_log`, `metric_log`, ...) are off; `query_log`, `part_log`, `error_log` and
  the thread/view logs keep 14 days.

## Moving from the old compose file

`compose.yml` uses the same volume, `clickhouse_ch_data`, when the old file ran from a folder named `clickhouse`
(check with `docker volume ls`). Before switching:

1. Back up the data. After the upgrade, 24.8 may not be able to open it.
2. 24.8 to 26.8 is a two-year jump. Upgrade through the LTS releases in between, on a copy of the volume first.
3. The passwordless `default` user stops working: move clients to their own users.
4. Remove `docker-compose.yml`. Compose prefers `compose.yml` but warns while both exist. The old volume
   `clickhouse_ch_logs` is no longer used.

## Limits

- One node, no replica and **no backup script yet**: losing the `ch_data` volume loses the data.
- No TLS: keep the ports on loopback or behind a TLS proxy.
- `../monitor` does not scrape it yet.

## Rollback

Set the previous `CLICKHOUSE_VERSION` in `.env`, `docker compose build`, `docker compose up -d --wait`. An older version
may not open data written by a newer one. `docker compose down` keeps the data; `down -v` deletes it.
