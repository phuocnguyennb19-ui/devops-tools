# postgres-stack

Single-node PostgreSQL, run with Docker Compose on the external network `devops-net`. Same layout as
`../kafka`: one image built from `image/`, settings in `.env`, the password in a secret file.

| Service | Image built from | Upstream (pinned by version, no digest) |
|---|---|---|
| `postgres` | `image/postgres.dockerfile` | `postgres:18.7-alpine3.24` |

Images are tagged `${IMAGE_REGISTRY}/postgres:${POSTGRES_STACK_TAG}` (publish with `docker compose push`). The
upstream version lives in the Dockerfile (`ARG POSTGRES_VERSION`), not in `.env`.

## First-time setup

1. `.env`: copy from `.env.example` and fill it in. It is used twice: compose interpolation (image tag, port,
   limits) and `env_file` for the container at runtime (everything under "Container variables"). It is never copied into
   the image (`.dockerignore` excludes everything, the Dockerfile has no `COPY`). Keep secrets out of it:
   env_file values are visible in `docker inspect`. Do not change `POSTGRES_PASSWORD_FILE` and the two auth
   settings: nothing overrides `.env` any more. On an existing `.env`, `scripts/init.sh` adds the missing keys.
   - Network: `docker network create devops-net` if it does not exist yet.
2. Superuser password (user `POSTGRES_USER`, default `postgres`):

   ```bash
   mkdir -p secrets && chmod 700 secrets
   openssl rand -base64 32 | tr -dc 'A-Za-z0-9' | head -c 32 > secrets/postgres_superuser_password
   chmod 0444 secrets/postgres_superuser_password   # the container runs as uid 70 and must be able to read it
   ```

   It is read through `POSTGRES_PASSWORD_FILE`, so it does not show up in `docker inspect`. It is applied only on
   the first start with an empty volume; to change it later use `ALTER ROLE ... PASSWORD` and update the file.

## Build, check, deploy

```bash
docker compose --env-file .env.example config --quiet        # render
hadolint image/postgres.dockerfile
docker compose build                                          # uses POSTGRES_STACK_TAG from .env
trivy image -q --scanners vuln --severity HIGH,CRITICAL --ignore-unfixed \
  registry.example.com/devops/postgres:$POSTGRES_STACK_TAG
docker compose up -d
docker compose ps                                             # must be "healthy"
```

Use a new tag for every build (`YYYY.MM.DD-N`): `apk upgrade` pulls the latest patches, so two builds with the same
tag can differ.

Connect: from devops-net `postgres:5432`; from the host `127.0.0.1:${POSTGRES_PORT}`. Create one role and database
per application instead of using the superuser:

```bash
docker exec -it postgres psql -U postgres -c "CREATE ROLE app LOGIN PASSWORD '...';" -c "CREATE DATABASE app OWNER app;"
```

## Shared by the stacks

Every stack in `devops-stacks/` that needs a database uses this server, one role and database each:

| Client | Role | Databases | Password file (mounted by both sides) |
|---|---|---|---|
| `../kong` (`kong-migrations`, `kong_cp`) | `kong` | `kong` | `secrets/kong_pg_password` |
| `../peerdb` (flow-*, peerdb-server) | `peerdb` | `peerdb` | `secrets/peerdb_catalog_password` |
| `../peerdb` (temporal, temporal-schema) | `temporal` | `temporal`, `temporal_visibility` | `secrets/temporal_db_password` |
| `../keycloak` (`keycloak`) | `keycloak` | `keycloak` | `secrets/keycloak_db_password` |
| `../metabase` (`metabase`) | `metabase` | `metabase` | `secrets/metabase_db_password` |
| `../monitor` (`postgres-exporter`) | `postgres_exporter` (`pg_monitor`) | reads `postgres` | `secrets/postgres_exporter_password` |

Clients join `devops-net` and connect to `postgres:5432`. Order on a new host:

```bash
docker network create devops-net                 # once
scripts/provision.sh secrets                       # creates the missing secret files (0444, dir 0700)
docker compose up -d --wait
scripts/provision.sh apply                         # roles + databases; rerun after rotating a secret file
```

Then start `../kong` (`make up`), `../peerdb` (`scripts/deploy.sh up`), `../keycloak`, `../metabase`
(`scripts/deploy.sh up`) and `../monitor`. Kafka, Redis, OpenResty, Elasticsearch and Jaeger do not use PostgreSQL. `max_connections` defaults to 400 here (Temporal + PeerDB alone needed 300;
Keycloak's pool is capped at `KC_DB_POOL_MAX_SIZE`, default 20; Metabase's at `MB_DB_POOL_MAX_SIZE`, default 15).

A server provisioned before Keycloak was added: `scripts/provision.sh secrets` (creates only
`keycloak_db_password`), `docker compose up -d` (mounts the new secret), then `scripts/provision.sh apply`. Same for
Metabase (`metabase_db_password`); `../metabase/scripts/check-postgres.sh` says which step is missing.

## Rollback

Set `POSTGRES_STACK_TAG` back to the previous tag (the old image is still local), then `docker compose up -d`. Data
lives in the volume `postgres-stack_postgres-data` and is not touched. A different **major** version cannot open the
data directory: major upgrades need `pg_dump`/restore or `pg_upgrade`.

## Hardening

Runs as uid 70 from the start (no gosu, `cap_drop: ALL`, `no-new-privileges`), SCRAM-SHA-256 for local and host
auth, port bound to loopback by default, memory limit without swap, pids and nofile limits, log rotation.

## Images and CVEs

`apk upgrade` at build time and `gosu` removed (Go stdlib CVEs; never called because the container does not start as
root). Scan 2026-12-10 (`trivy image --severity HIGH,CRITICAL --ignore-unfixed`, tag `2026.12.10-1`): **0**.

## Backup and restore

`scripts/backup.sh` dumps the roles and every database to `backups/postgres-<UTC time>/` (with `SHA256SUMS`) while the
server runs. Nothing runs it by itself; on the server, add to the crontab of a user in the `docker` group:

```cron
15 2 * * * /path/to/devops-stacks/postgres/scripts/backup.sh --keep 14 >> /var/log/postgres-backup.log 2>&1
```

- The dumps hold application data and password hashes: the folder is 0700. Copy it to another host or bucket
  (encrypted); a backup on the same disk does not survive losing the disk.
- Also keep `secrets/` and the encryption keys of `../peerdb` and `../metabase`: without them the stored credentials
  in their databases are unreadable.

```bash
scripts/restore.sh backups/postgres-<time> kong             # drill: into a new database kong_restore
scripts/restore.sh backups/postgres-<time> kong --replace   # DESTRUCTIVE: replaces kong; stop ../kong first
```

New server: `scripts/provision.sh apply` (roles and empty databases), then `restore.sh ... --replace` per database.
**Not verified yet:** run one backup and one drill restore before relying on it.

## Known limits (not HA)

- One instance: losing the node means losing the service. No replica or failover.
- Backups are dumps (below): a restore loses what was written since the last one. No WAL archiving, so no
  point-in-time recovery.
- No TLS on the server: keep the bind address on loopback or firewall it to trusted networks.

## Configuration files

`config/postgresql.conf` (mounted read-only): static server settings. Sizing stays in `.env` (`POSTGRES_*`), passed as
flags that win over the file. `docker compose restart` applies a change.
