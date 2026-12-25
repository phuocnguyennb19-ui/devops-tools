# peerdb

> **devops-stacks: shared PostgreSQL.** In this copy the `catalog` service, `image/postgres.dockerfile`,
> `image/initdb/10-roles.sh` and the `postgres_password` secret are gone. The databases `peerdb`, `temporal`
> and `temporal_visibility` (roles `peerdb`, `temporal`) live in the shared PostgreSQL of `../postgres`
> (`postgres:5432` on `devops-net`), created by `../postgres/scripts/provision.sh apply`; their passwords are
> `../postgres/secrets/{peerdb_catalog_password,temporal_db_password}`. `deploy.sh backup/restore` run
> `pg_dump`/`pg_restore` inside the `postgres` container as its superuser. `POSTGRES_VERSION` and `CATALOG_*`
> no longer exist; size the shared server in `../postgres/.env`. Where the sections below say "catalog",
> read "the shared PostgreSQL".

[PeerDB](https://github.com/PeerDB-io/peerdb) (Postgres CDC and replication to ClickHouse,
Snowflake, BigQuery, Postgres, Kafka, S3, ...) with Docker Compose on one Linux VM, behind the
OpenResty gateway (`../openresty`). Self-hosted equivalent of the upstream quickstart
(`docker-compose.yml` of the PeerDB repository), hardened for a long-running deployment.

```
compose.yml                    catalog, temporal (+ schema/namespace jobs), flow-migrate, flow-api,
                               flow-worker, flow-snapshot-worker, peerdb-server, peerdb-ui
image/flow.dockerfile          PeerDB flow built from the release source (Go 1.27.5, x/net bump), uid 1000
image/buf.gen.flow.yaml        local-plugin buf template for the generated gRPC code (build stage)
image/peerdb-server.dockerfile release binary of peerdb-server on a patched alpine:3.24.4, uid 1000
image/peerdb-ui.dockerfile     release Next.js build on node:24.23.0-alpine3.24 without npm, uid 1000
image/temporal.dockerfile      temporal-server + temporal-sql-tool + temporal CLI from source, uid 1000
image/postgres.dockerfile      postgres:18.7-alpine3.24 + apk upgrade, gosu removed, uid 70
image/initdb/10-roles.sh       first start only: roles peerdb and temporal, their databases
image/file-env.sh              entrypoint shim: <NAME>_FILE secrets -> environment, then exec
image/temporal-run.sh          temporal image commands: server | schema | namespace
config/temporal/dynamicconfig.yaml  Temporal dynamic config (mounted read-only)
scripts/deploy.sh              secrets | check | build | up | down | status | backup | restore DIR
docs/vulnerability-scan.md     Trivy results and accepted findings
.trivyignore.yaml              accepted findings (exact IDs, reason, expiry)
.env.example                   stack variables (copy to .env, chmod 600); no secrets
```

Never committed (`.gitignore`): `.env`, `secrets/`, `backups/`, `reports/`, `.deploy-history`.
The build context only contains the files listed in `.dockerignore`.

## Architecture

```mermaid
flowchart LR
  user([Browser]) -->|HTTPS| proxy[OpenResty<br/>devops-net]
  proxy -->|:3000| ui[peerdb-ui]
  psql([psql via SSH tunnel]) -->|127.0.0.1:9900| server[peerdb-server]
  ui -->|HTTP :8113| api[flow-api]
  server -->|gRPC :8112| api
  api --> temporal[temporal :7233]
  worker[flow-worker] --> temporal
  snap[flow-snapshot-worker] --> temporal
  api & worker & snap & server --> catalog[(catalog PostgreSQL<br/>peerdb, temporal, temporal_visibility)]
  temporal --> catalog
  worker & snap -->|egress| peers[(Source / destination databases,<br/>S3 staging)]
```

| Service | Role | Kind |
|---|---|---|
| `catalog` | PostgreSQL 18: database `peerdb` (PeerDB catalog) and `temporal`, `temporal_visibility` | long-running |
| `temporal-schema` | `temporal-sql-tool setup-schema` + `update-schema` on both Temporal databases | job, exits 0 |
| `temporal` | Temporal server, all services in one process | long-running |
| `temporal-namespace` | creates namespace `default` and search attribute `MirrorName` | job, exits 0 |
| `flow-migrate` | `peer-flow migrate`: PeerDB catalog migrations | job, exits 0 |
| `flow-api` | gRPC :8112 + HTTP gateway :8113 used by the UI and peerdb-server | long-running |
| `flow-worker` | Temporal worker: CDC sync, normalize, mirror lifecycle | long-running |
| `flow-snapshot-worker` | Temporal worker: initial snapshots (holds the exported snapshot) | long-running |
| `peerdb-server` | Postgres-wire SQL interface :9900 (`CREATE PEER`, `CREATE MIRROR`) | long-running |
| `peerdb-ui` | Next.js UI :3000 | long-running |

Differences from the upstream quickstart, and why:

- Images are built here and pinned by version, not `stable-*`/`latest`; every fixable CVE is
  fixed (see "Images and tagging").
- `temporalio/auto-setup` is replaced by the plain server plus explicit `temporal-schema` and
  `temporal-namespace` jobs: auto-setup is a development image and is no longer published after 1.29.
  `temporal-admin-tools` and `temporal-ui` are not deployed; the `temporal` CLI is in the
  temporal image (`docker compose exec temporal temporal workflow list`).
- PeerDB and Temporal use separate non-superuser roles, each owning only its databases; the
  quickstart uses the `postgres` superuser with password `postgres` for everything.
- No `wal_level=logical`, `trust` replication rule or 2048 connections on the catalog: those exist
  in the quickstart so the catalog can double as a demo source database.
- No MinIO: ClickHouse destinations stage through an external S3/GCS bucket (see "ClickHouse staging").
- Peer credentials in the catalog are encrypted (`PEERDB_ENC_KEYS`); the quickstart stores them in clear.
- The UI requires a password (`PEERDB_PASSWORD`), and Lua scripting is off by default.

## Images and tagging

| Image | Built from | Runs as |
|---|---|---|
| `${IMAGE_REGISTRY}/peerdb-flow:${PEERDB_VERSION}-r${STACK_REVISION}` | source `PeerDB-io/peerdb@v0.37.18` on `golang:1.27.5-alpine3.24` → `alpine:3.24.4` | 1000:1000 |
| `${IMAGE_REGISTRY}/peerdb-server:${PEERDB_VERSION}-r${STACK_REVISION}` | `ghcr.io/peerdb-io/peerdb-server:stable-v0.37.18` (binary) → `alpine:3.24.4` | 1000:1000 |
| `${IMAGE_REGISTRY}/peerdb-ui:${PEERDB_VERSION}-r${STACK_REVISION}` | `ghcr.io/peerdb-io/peerdb-ui:stable-v0.37.18` (app) → `node:24.23.0-alpine3.24` | 1000:1000 |
| `${IMAGE_REGISTRY}/peerdb-temporal:${TEMPORAL_VERSION}-r${STACK_REVISION}` | source `temporalio/temporal@v1.32.3`, `temporalio/cli@v1.10.4` → `alpine:3.24.4` | 1000:1000 |
| `${IMAGE_REGISTRY}/peerdb-postgres:${POSTGRES_VERSION}-r${STACK_REVISION}` | `postgres:18.7-alpine3.24` | 70:70 |

- Versions checked on 2026-12-09: PeerDB `v0.37.18` (latest release, `stable-v0.37.18` images on
  GHCR), Temporal server `v1.32.3`, CLI `v1.10.4`, Go `1.27.5`, Node `24.23.0`, Alpine `3.24.4`,
  PostgreSQL `18.7` (19.0 is new; PeerDB's quickstart uses 18).
- Upstream images are pinned by version tag (no digest). Git sources are pinned by tag and the
  build checks the commit (`ADD --checksum=<commit>`): `PEERDB_COMMIT`, `TEMPORAL_COMMIT`.
- Tags are immutable: `<upstream version>-r<STACK_REVISION>`. `scripts/deploy.sh build` refuses to
  rebuild a tag that already exists, so every rebuild (new upstream version, monthly `apk upgrade`)
  gets a new `STACK_REVISION`. The previous tags stay available for rollback.
- Registry/repository: `IMAGE_REGISTRY` in `.env` (`registry.example.com/devops`; the
  repositories are `peerdb-flow`, `peerdb-server`, `peerdb-ui`, `peerdb-temporal`,
  `peerdb-postgres`). Publish after a passing build with `docker compose push`; on the VM,
  `docker compose pull` instead of building.
- One flow image serves flow-api, both workers and flow-migrate (upstream publishes three images
  that differ only in their entrypoint).
- PeerDB is AGPL-3.0, Temporal is MIT.

## Prerequisites

- Docker Engine with Compose v2; `hadolint`, `shellcheck`, `trivy` and `openssl` for `check`/`secrets`.
- Build host: network access to GitHub, GHCR, ECR Public (`public.ecr.aws`), `proxy.golang.org` and `buf.build`
  (googleapis protos); ~4 GB free RAM for the Go builds.
- The external network `devops-net` (`docker network create devops-net`), shared with OpenResty and the PostgreSQL of ../postgres.
- Source databases prepared for CDC (logical replication, a replication user):
  https://docs.peerdb.io/connect/postgres/.

## Configuration reference

`.env` (from `.env.example`, chmod 600):

| Variable | Default (example) | Purpose |
|---|---|---|
| `IMAGE_REGISTRY` | `registry.example.com/devops` | Registry/repository prefix of the five images |
| `STACK_REVISION` | `1` | Build revision in the image tags |
| `PEERDB_VERSION` / `PEERDB_COMMIT` | `v0.37.18` / `7259ca8…` | PeerDB release tag and the commit it must point to. Upgrading migrates the catalog |
| `TEMPORAL_VERSION` / `TEMPORAL_COMMIT` | `v1.32.3` / `c8674d7…` | Temporal server tag and commit. Upgrading migrates the Temporal schema |
| `POSTGRES_VERSION` | `18.7-alpine3.24` | Catalog PostgreSQL tag; a major change needs dump/restore |
| `PEERDB_PUBLIC_URL` | `https://peerdb.example.com` | `NEXTAUTH_URL` of the UI (login redirects, cookies) |
| `LOCAL_BIND` / `PEERDB_UI_PORT` / `PEERDB_SERVER_PORT` | `127.0.0.1` / `3000` / `9900` | Host publish address and ports |
| `PEERDB_TEMPORAL_NAMESPACE` | `default` | Temporal namespace of the mirrors |
| `PEERDB_CURRENT_ENC_KEY_ID` | `key1` | Key in `secrets/peerdb_enc_keys` that encrypts new peer credentials |
| `PEERDB_ALLOWED_TARGETS` | empty (all) | Restrict destination types, e.g. `CLICKHOUSE,POSTGRES` |
| `PEERDB_CLICKHOUSE_ALLOWED_DOMAINS` | empty (all) | Restrict ClickHouse peer hosts |
| `PEERDB_ENABLE_SCRIPTING` | `false` | Lua row transformations in the UI |
| `PEERDB_SERVER_LOG_LEVEL` | `info` | `RUST_LOG` of peerdb-server |
| `PEERDB_CLICKHOUSE_AWS_*` | empty | S3/GCS staging bucket for ClickHouse destinations |
| `TEMPORAL_NAMESPACE_RETENTION` | `72h` | Retention of closed workflow histories |
| `TEMPORAL_HISTORY_SHARDS` | `4` | Fixed once the Temporal database exists |
| `TEMPORAL_LOG_LEVEL` | `warn` | Temporal server log level |
| `*_CPUS` / `*_MEMORY` | see `.env.example` | Container limits (see "Sizing") |
| `FLOW_WORKER_GOMEMLIMIT` / `FLOW_SNAPSHOT_GOMEMLIMIT` | `1800MiB` / `900MiB` | Go soft memory limit, ~90 % of the container limit |
| `CATALOG_SHARED_BUFFERS` | `256MB` | PostgreSQL `shared_buffers` (~25 % of `CATALOG_MEMORY`) |

Secrets: files in `secrets/` (dir 0700, files 0444 so uid 70 and 1000 can read them), mounted at
`/run/secrets/<name>` and passed as `<NAME>_FILE`; `image/file-env.sh` exports the value just
before the process starts, so `docker inspect` and the compose file only show paths.
`scripts/deploy.sh secrets` creates the missing ones and never overwrites.

| File | Used as | Notes |
|---|---|---|
| `postgres_password` | `POSTGRES_PASSWORD_FILE` (superuser) | Only for maintenance (`deploy.sh backup/restore`); no application uses it |
| `peerdb_catalog_password` | role `peerdb`, `PEERDB_CATALOG_PASSWORD` | Set at the first initdb; changing it later needs `ALTER ROLE` too |
| `temporal_db_password` | role `temporal`, Temporal `POSTGRES_PWD` | Same as above |
| `peerdb_enc_keys` | `PEERDB_ENC_KEYS` (`[{"id":"key1","value":"<base64 32 bytes>"}]`) | Encrypts peer credentials in the catalog. **Back it up with the dumps.** Rotate by adding a key to the list and switching `PEERDB_CURRENT_ENC_KEY_ID`; never remove a key still used by a peer |
| `peerdb_password` | `PEERDB_PASSWORD` | UI login and the SQL interface password |
| `nextauth_secret` | `NEXTAUTH_SECRET` | Signs UI sessions; changing it logs everyone out |

Fixed in `compose.yml`: catalog at `catalog:5432`, database/role `peerdb`, Temporal at
`temporal:7233` on `postgres12` with databases `temporal`/`temporal_visibility`,
`PEERDB_MIGRATIONS_DISABLED=true` on peerdb-server (flow-migrate migrates),
`TEMPORAL_ALLOW_NO_AUTH=true` (Temporal is on the internal network only).
Other PeerDB settings: https://docs.peerdb.io/ (environment variables of the flow components and
the dynamic settings under *Settings* in the UI).

### ClickHouse staging

ClickHouse destinations stage data in S3 or GCS. Set `PEERDB_CLICKHOUSE_AWS_S3_BUCKET_NAME`,
`..._AWS_REGION` and (for GCS/MinIO) `..._AWS_ENDPOINT_URL_S3`. Credentials: add secrets
`clickhouse_s3_access_key_id`/`clickhouse_s3_secret_access_key` and the variables
`PEERDB_CLICKHOUSE_AWS_CREDENTIALS_AWS_ACCESS_KEY_ID_FILE` /
`PEERDB_CLICKHOUSE_AWS_CREDENTIALS_AWS_SECRET_ACCESS_KEY_FILE` to `x-flow-env` and the flow
services' `secrets:`. The bucket can also be configured per peer in the UI instead. Not tested here.

## Ports and networks

| Port | Where | Exposure |
|---|---|---|
| 3000/tcp (UI) | peerdb-ui | Host `${LOCAL_BIND}:${PEERDB_UI_PORT}` (loopback) and `devops-net` |
| 9900/tcp (Postgres wire, SQL interface) | peerdb-server | Host `${LOCAL_BIND}:${PEERDB_SERVER_PORT}` (loopback) |
| 8112/tcp (gRPC), 8113/tcp (HTTP) | flow-api | `backend` only, not published; no authentication: keep it internal |
| 7233/tcp (gRPC), 9090/tcp (metrics) | temporal | `backend` only |
| 5432/tcp | catalog | `backend` only |

Networks: `backend` is `internal: true` (no route out). `egress` (plain bridge) gives flow-api,
both workers and peerdb-server outbound access to the source/destination databases and S3/GCS;
allow those destinations in the VM firewall. Remote access without the proxy:
`ssh -L 3000:127.0.0.1:3000 -L 9900:127.0.0.1:9900 <vm>`.

Source databases see connections from the VM's address: allow it in their `pg_hba.conf` /
security groups. PeerDB creates a publication and a replication slot per mirror on the source.

## Start, stop, status

```bash
cp .env.example .env && chmod 600 .env   # fill in IMAGE_REGISTRY, PEERDB_PUBLIC_URL
scripts/deploy.sh secrets                # then copy secrets/peerdb_enc_keys to the password vault
scripts/deploy.sh build                  # build the five images, lint, Trivy gate (or: docker compose pull)
scripts/deploy.sh up                     # check + up -d --wait (jobs run first, ~1 min)
scripts/deploy.sh status                 # docker compose ps + flow-api version + UI + SQL interface
scripts/deploy.sh down                   # stop; the catalog-data volume and secrets are kept
docker compose logs -f flow-worker       # logs (stdout, json-file 10 MB x 5 per container)
```

Startup order (compose `depends_on`): catalog healthy → temporal-schema and flow-migrate exit 0
→ temporal healthy → temporal-namespace exits 0 → flow-api, flow-worker, flow-snapshot-worker →
flow-api healthy → peerdb-server, peerdb-ui. The three jobs run on every `up` and are idempotent.

`docker compose down` stops the workers with SIGTERM and a 2-minute grace period; running mirrors
continue from their last checkpoint after the next `up` (the replication slot on the source keeps
WAL in the meantime, so do not leave a stack with active mirrors stopped for long).

First visit `PEERDB_PUBLIC_URL`, log in with `secrets/peerdb_password`, then create peers and mirrors
in the UI, or with SQL:

```bash
psql "host=127.0.0.1 port=9900 user=peerdb password=$(cat secrets/peerdb_password)"   # any user name
```

## Health check and readiness

| Check | Command | Healthy |
|---|---|---|
| Compose healthchecks | `docker compose ps -a` | long-running services `(healthy)`, jobs `Exited (0)`; `up --wait` blocks on it |
| flow-api | `docker compose exec flow-api wget -qO- http://127.0.0.1:8113/v1/version` | `{"version":"v0.37.18", ...}` |
| UI | `curl -fsS -o /dev/null -w '%{http_code}' http://127.0.0.1:3000/favicon.ico` | `200` |
| SQL interface | `docker compose exec peerdb-server pg_isready -h 127.0.0.1 -p 9900` | `accepting connections` |
| Temporal | `docker compose exec temporal temporal operator cluster health --address 127.0.0.1:7233` | `SERVING` |
| Catalog | `docker compose exec catalog pg_isready -U postgres` | `accepting connections` |
| Mirrors | UI *Mirrors*, or `docker compose exec temporal temporal workflow list --address 127.0.0.1:7233 --query 'ExecutionStatus="Running"'` | one running `CDCFlowWorkflow` per CDC mirror |

The workers expose no port: their healthcheck only proves the process runs and reaches Temporal.
A worker that is up but not processing shows as mirror lag in the UI.

## Data persistence and volumes

| Data | Host side | Container path | Owner / mode | Kind |
|---|---|---|---|---|
| Catalog: peers (encrypted credentials), mirrors, settings, Temporal workflow state | named volume `peerdb_catalog-data` | `/var/lib/postgresql` (PGDATA `18/docker`) | 70:70, 0700 | **Persistent: back up** |
| Secrets | `./secrets/*` | `/run/secrets/*` | host user, dir 0700, files 0444 | **Persistent: back up off the VM** |
| Temporal dynamic config | `./config/temporal/dynamicconfig.yaml` | `/etc/temporal/dynamicconfig/peerdb.yaml` (ro) | host user, 0644 | Config, in git |
| peerdb-server logs | tmpfs (64 MB) | `/var/log/peerdb` | 1000:1000, 0750 | Temporary |
| Next.js cache | tmpfs (128 MB) | `/app/.next/cache` | 1000:1000, 0750 | Temporary |
| Temp files | tmpfs | `/tmp` (catalog, peerdb-server, peerdb-ui) | owner uid, 1770 | Temporary |
| PostgreSQL socket | tmpfs | `/var/run/postgresql` | 70:70 | Temporary |
| Dumps | `./backups/<dir>/*.dump` | n/a | host user, dir 0700, files 0600 | Copy off the VM |

PeerDB's flow components keep no local state: mirror progress lives in the catalog (Temporal
workflow state and PeerDB's tables) and in the replication slots on the source databases.
Root filesystems are read-only everywhere.

## Backup and restore

Requirements: a daily backup and one before every upgrade; keep 14 days on the VM and copy every
backup (pre-upgrade ones kept until the next upgrade) plus `secrets/peerdb_enc_keys` off the VM.
Target RPO 24 h for the configuration (peers, mirrors, settings), RTO ~30 min (not timed here).

```bash
scripts/deploy.sh backup     # backups/peerdb-<time>-<PEERDB_VERSION>-temporal-<TEMPORAL_VERSION>/{peerdb,temporal,temporal_visibility}.dump
```

Cron example (VM user that runs the stack):

```cron
15 2 * * * cd /srv/peerdb && scripts/deploy.sh backup >> backups/backup.log 2>&1 && find backups -mindepth 1 -maxdepth 1 -type d -mtime +14 -exec rm -r {} +
```

Restore (drops the three databases; asks you to type `restore`):

```bash
# PEERDB_VERSION/TEMPORAL_VERSION in .env must equal the versions in the directory name,
# and secrets/peerdb_enc_keys must hold the keys in use when the backup was taken.
scripts/deploy.sh restore backups/peerdb-<time>-<versions>
```

It stops everything except the catalog, recreates the databases with their owners, runs
`pg_restore --exit-on-error`, then `up --wait`. On a new VM: restore `secrets/` first, `up`
(initdb creates the roles from the secrets), then `restore`.

What a restore means for CDC: the dump holds each mirror's last synced LSN as of the backup.
On the source, the replication slot has already advanced past changes that were confirmed after
the backup; PeerDB then continues from the slot, so those changes are **not** replayed into the
destination. After restoring an older backup, resync the affected mirrors (UI: mirror → *Resync*)
or verify row counts. A same-day restore after a catalog loss is the normal use.

## Upgrade and rollback

Upgrade:

```bash
scripts/deploy.sh backup
# .env: PEERDB_VERSION=<new tag>, PEERDB_COMMIT=<its commit>, STACK_REVISION=<n+1>
#   git ls-remote https://github.com/PeerDB-io/peerdb.git 'refs/tags/<tag>^{}' 'refs/tags/<tag>'
scripts/deploy.sh build && scripts/deploy.sh up
```

Read the release notes first (https://github.com/PeerDB-io/peerdb/releases): flow-migrate migrates
the catalog one way. For Temporal, upgrade one minor version at a time (Temporal's rule); the
`temporal-schema` job applies the new schema versions before the server starts.
Re-check the module bumps in `image/*.dockerfile` (drop them once upstream ships the fix) and the
plugin versions in `image/buf.gen.flow.yaml` against the new `buf.gen.yaml`.
`.deploy-history` records every `up` (time, versions, revision).

Rollback:

- Only `STACK_REVISION` changed (OS patches): put the previous value back in `.env` and
  `scripts/deploy.sh up`.
- `PEERDB_VERSION` or `TEMPORAL_VERSION` changed: `scripts/deploy.sh down`, put the previous
  versions/commit/`STACK_REVISION` back, `scripts/deploy.sh up`, then
  `scripts/deploy.sh restore backups/<pre-upgrade dir>`. Mirror changes made after the upgrade
  are lost, and see the CDC note under "Backup and restore".
- `POSTGRES_VERSION` major change: the data directory is not compatible; back up with the old
  version, start the new one on an empty volume, restore.

## Reverse proxy (OpenResty)

Add a site to `../openresty/config/nginx/conf.d/peerdb.conf` (see that
folder's CLAUDE.md), then `make test` and `make reload` there. TLS is terminated by
Cloudflare in front of OpenResty, so `PEERDB_PUBLIC_URL` is `https://…`. Not tested here.

```nginx
server {
    listen 8080;
    server_name peerdb.example.com;

    if ($allowed_ip = 0) {
        return 403;
    }

    location / {
        set $backend peerdb-ui:3000;
        proxy_pass http://$backend;
        include snippets/proxy-headers.conf;
        proxy_read_timeout 300s;
    }
}
```

Keep the IP allowlist: the UI can read and change every replication and holds peer connection
details. Do not proxy flow-api (8112/8113): it has no authentication.

## Observability

- Temporal metrics: Prometheus format on `temporal:9090/metrics` (backend network only). A
  Prometheus that should scrape it must join the `backend` network (add it as an external
  network in the Monitor stack) or get a dedicated monitoring network here.
- PeerDB metrics: OpenTelemetry (OTLP push), off by default. Enable with
  `ENABLE_OTEL_METRICS=true` and `OTEL_EXPORTER_OTLP_METRICS_ENDPOINT=<collector>` in `x-flow-env`
  (the collector must be reachable on `egress` or `backend`). Not tested here.
- Logs: stdout/stderr of every container → Docker json-file (10 MB × 5); a host log shipper that
  reads the Docker json-file logs collects them with no extra config. Mirror errors also appear
  in the UI (*Mirrors → Errors*).
- Alerts: PeerDB sends mirror alerts (slot lag, errors) to Slack or e-mail, configured in the UI
  (*Alert config*). Suggested Prometheus/host alerts: any container unhealthy or restarting,
  catalog disk usage, and on each source database `pg_replication_slots` retained WAL.

## Security summary

Non-root in every container (fixed uids 1000/70), read-only root filesystems, `cap_drop: ALL`,
`no-new-privileges`, `init: true`, `pids_limit`, CPU/memory limits; catalog, Temporal and flow-api
on an internal network; UI and SQL interface on loopback (UI also on `devops-net`, for OpenResty);
secrets as files (`_FILE` variables, not values in compose or `docker inspect`); SCRAM-SHA-256
for every database role; separate least-privilege roles for PeerDB and Temporal, each owning only
its databases (`REVOKE ALL ... FROM PUBLIC`); peer credentials encrypted with AES-256 in the
catalog; UI behind a password; scripting off. Scan results:
[docs/vulnerability-scan.md](docs/vulnerability-scan.md).

Known limits: one shared `PEERDB_PASSWORD` (no per-user accounts in the open-source UI), no TLS
between containers (single host, internal network), no authentication on flow-api and Temporal
(internal network only).

## Sizing

Starting points, not measured here; adjust from container metrics and mirror lag.

| Load | `FLOW_WORKER_MEMORY`/`CPUS` | `FLOW_SNAPSHOT_MEMORY`/`CPUS` | `CATALOG_MEMORY` | VM |
|---|---|---|---|---|
| a few mirrors, < 1k changes/s | 2g / 2 | 1g / 1 | 1g | 4 vCPU, 8 GB |
| 10+ mirrors or large initial loads | 4–8g / 4 | 4g / 2 | 2g | 8 vCPU, 16 GB |

Initial snapshots are the heaviest phase (parallel table copies, `snapshot_num_rows_per_partition`
and `snapshot_max_parallel_workers` in the mirror settings). Keep `GOMEMLIMIT` ~90 % of the
worker's memory limit. Disk: the catalog stays small (Temporal histories are trimmed by
`TEMPORAL_NAMESPACE_RETENTION`); the source databases need room for WAL retained by the slots.

## Verification

Filled in from real runs below; see the end of this file.

## Own database

`scripts/init.sh --own-db` runs peerdb with its own PostgreSQL (`compose.db.yml`, container `peerdb-db`) instead of `../postgres`.
Moving existing data and rollback: `../README.md`, "One database per tool".
