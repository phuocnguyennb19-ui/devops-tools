# docker-compose-devops-stacks

Hardened Docker Compose stacks for self-hosted DevOps tooling: databases, streaming, gateway, identity, observability
and BI. Every value in this repository is an example: no secret, real domain or real client IP.

| Group | Folders |
|---|---|
| Databases, cache | `postgres` (tooling), `postgres-app` (your services), `document-db` (MongoDB), `redis` (Valkey), `clickhouse` |
| Object storage | `seaweedfs` (S3 API) |
| Streaming, CDC | `kafka`, `peerdb` |
| Gateway, identity | `openresty`, `kong`, `keycloak` |
| Logs, metrics, traces | `monitor`, `fluent-bit`, `opensearch`, `elasticsearch`, `jaeger` |
| UI | `metabase`, `swagger`, `melaio` |
| Deployment | `ansible`, `tools/make-setup.sh` |

## Quick start

```bash
docker network create devops-net          # once per host, shared by the stacks
cd postgres && scripts/init.sh            # creates .env and the secrets it can generate
```

Then follow each folder's README. Start `postgres` first: Kong, PeerDB, Keycloak, Metabase and the PostgreSQL exporter
of `monitor` use it and read their passwords from `../postgres/secrets/`, so keep the folders side by side.

## One database per tool

By default Keycloak, Kong, Metabase and PeerDB share the server in `postgres`. Each can run its own PostgreSQL instead
(`compose.db.yml`: container `<tool>-db`, internal network, no host port), one tool at a time:

```bash
cd keycloak
scripts/init.sh --own-db              # passwords in secrets/, COMPOSE_FILE=compose.yml:compose.db.yml in .env
docker compose up -d --wait           # kong: make up; metabase, peerdb: scripts/deploy.sh up
```

Every script of the folder (check, backup, restore) then uses that database. Settings: `<tool>/db/postgresql.conf`,
`DB_MEMORY` and `DB_CPUS` in `.env`. With Ansible: `stack_own_db: [keycloak]` (sets up `monitor` too).

To monitor it, once the tool is up: `cd monitor && scripts/init.sh --own-db keycloak && scripts/deploy.sh up`. For a
database created before `postgres_exporter_password` existed, first run in the tool's folder: `scripts/init.sh`,
`docker compose up -d --wait`, then `docker compose exec keycloak-db /docker-entrypoint-initdb.d/provision.sh`.

**The new database starts empty.** To move an existing one (Keycloak here; Kong and Metabase: same commands with their
own names, the password file is `kong_pg_password` for Kong):

```bash
docker compose stop keycloak          # still in shared mode: nothing writes any more
umask 077
docker exec postgres sh -c 'PGPASSWORD=$(cat /run/secrets/keycloak_db_password) pg_dump -h 127.0.0.1 -U keycloak -Fc keycloak' > keycloak.dump
scripts/init.sh --own-db
docker compose up -d --wait keycloak-db
docker exec -i keycloak-db sh -c 'PGPASSWORD=$(cat /run/secrets/keycloak_db_password) pg_restore -h 127.0.0.1 -U keycloak -d keycloak --no-owner --no-privileges --exit-on-error' < keycloak.dump
docker compose up -d --wait
```

PeerDB has three databases: run `scripts/deploy.sh backup` in shared mode, `scripts/init.sh --own-db`, then
`scripts/deploy.sh restore backups/<dir>`. Metabase needs the same `secrets/metabase_encryption_secret_key` as before.

Rollback: remove the `COMPOSE_FILE` line from `.env` and start the tool again. The data in `postgres` was not touched, but
what was written since the move stays in the new database. `monitor` always expects the shared
`postgres` as well: if you stop it for good, its target shows as down and `TargetDown`/`PostgresDown` fire.

## Replace before use

| Example | Replace with |
|---|---|
| `registry.example.com/devops` | your image registry (`IMAGE_REGISTRY`) |
| `*.example.com` | your domains |
| `openresty/config/nginx/whitelist/ip.conf`, `ip-web.conf` | your client IPs |
| `kong/config/kong.yaml`, `swagger/config/swagger-config.json` | your services |
| `orders`, `users` in `postgres-app` | your databases |
| `ansible/inventories/*/hosts.yml` | your hosts |

## Configuration files

Static settings are in each tool's own config file; `.env` holds what changes per host and wins over the file.

| Tool | File |
|---|---|
| Grafana | `monitor/config/grafana/grafana.ini` |
| Prometheus, Alertmanager, Loki, Tempo, Alloy | `monitor/config/<tool>/` |
| Elasticsearch, Kibana | `elasticsearch/config/{elasticsearch.yml,kibana.yml,jvm.options.d/}` |
| OpenSearch, Dashboards | `opensearch/config/{opensearch.yml,dashboards.yml,security/}` |
| Fluent Bit | `fluent-bit/config/` |
| Jaeger | `jaeger/config/jaeger.yaml` |
| PostgreSQL | `postgres/config/postgresql.conf`, `postgres-app/config/postgresql.conf` |
| MongoDB | `document-db/config/mongod.conf` |
| Valkey | `redis/config/valkey.conf` |
| ClickHouse | `clickhouse/config/{server.xml,users.xml}` |
| Kafka, Kafka UI | `kafka/config/{server.properties,kafka-ui.yml}` |
| Keycloak | `keycloak/config/keycloak.conf` |
| SeaweedFS | `seaweedfs/config/filer.toml` |
| OpenResty | `openresty/config/nginx/` |
| Kong | `kong/env/kong.env` (server settings), `kong/config/kong.yaml` (services, routes, plugins) |
| Swagger UI | `swagger/config/swagger-config.json` |
| Temporal | `peerdb/config/temporal/dynamicconfig.yaml` |
| Metabase, PeerDB, RedisInsight, Melaio | `.env` only |

## Conventions

- Human administrators are named `admin`; service accounts are named after their tool (`kong`, `keycloak`,
  `metabase`, `peerdb`, `temporal`, `redisinsight`...). The PostgreSQL superuser is `postgres`.
- Settings are in `.env` (from `.env.example`), secrets in `secrets/`. Both are git-ignored. `kong/env/*.env` are
  committed: they hold settings only, never put a secret in them.
- `tools/make-setup.sh [stack]` packs the stacks into one self-extracting script for servers where the folders cannot
  be copied.
