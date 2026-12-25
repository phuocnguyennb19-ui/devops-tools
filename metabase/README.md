# metabase

Metabase OSS (BI) behind OpenResty, on the external network `devops-net`.
The application database is the shared PostgreSQL of `../postgres`, like Kong, PeerDB and Keycloak.

| Service | Image built from | Upstream (pinned by version, no digest) | Runs as |
|---|---|---|---|
| `metabase` | `image/metabase.dockerfile` | `metabase/metabase:v0.65.9.1` (artifacts) + `eclipse-temurin:25.0.5.1_2-jdk-alpine-3.24` (jlink) + `alpine:3.24.4` | 2000:2000 |

```
compose.yml                 metabase only; read-only, cap_drop ALL, limits, healthcheck, log rotation
image/metabase.dockerfile   org.json patched, jar stripped, jlinked JRE on Alpine
image/docker-entrypoint.sh  *_FILE secrets, plugin copy, JVM flags; Java runs as PID 1
plugins/                    extra driver jars baked into the image (empty, see plugins/README.md)
scripts/init.sh             first-time setup: .env + keys (never overwrites), checks ../postgres
scripts/check-postgres.sh   is ../postgres ready for Metabase (secret mounted, role logs in)?
scripts/deploy.sh           secrets | check | build | up | down | status | backup | restore FILE
```

Never committed (`.gitignore`): `.env`, `secrets/*`, `backups/`, `reports/`, `.deploy-history`.

## First start

Order on a new host (the shared PostgreSQL first):

```bash
docker network create devops-net                     # once
(cd ../postgres && scripts/provision.sh secrets && docker compose up -d --wait && scripts/provision.sh apply)
scripts/init.sh                                        # .env + secrets/metabase_{encryption,session}_secret_key
# .env: MB_SITE_URL
scripts/deploy.sh build                                # build, lint, Trivy gate (or: docker compose pull)
scripts/deploy.sh up                                   # check, check-postgres, up -d --wait (migrations ~1-2 min)
```

Host where `../postgres` already runs without Metabase: `(cd ../postgres && scripts/provision.sh secrets)` (creates
only `metabase_db_password`), `(cd ../postgres && docker compose up -d --wait)` (recreates postgres to mount the new
secret: a few seconds of downtime for every stack using it), `(cd ../postgres && scripts/provision.sh apply)`, then
`scripts/check-postgres.sh` until every line is OK.

Then open `MB_SITE_URL`, create the admin account, and in *Admin → Settings* set SMTP, SSO/LDAP if available and the
session timeout. Copy `secrets/metabase_encryption_secret_key` to the password vault: without it, the data-source
credentials in a restored database cannot be decrypted.

## Configuration (`.env`)

| Variable | Default | Purpose |
|---|---|---|
| `IMAGE_REGISTRY` | `registry.example.com/devops` | Registry/repository prefix of the image |
| `METABASE_VERSION` | `v0.65.9.1` | Upstream tag = image tag; a change migrates the database |
| `PG_HOST` / `PG_PORT` | `postgres` / `5432` | Shared PostgreSQL on `devops-net` |
| `MB_DB_POOL_MAX_SIZE` | `15` | Application DB pool (`MB_APPLICATION_DB_MAX_CONNECTION_POOL_SIZE`); the shared server allows 400 in total |
| `MB_SITE_URL` | (required) | Public URL: links in e-mails, alerts and embeds |
| `JAVA_TIMEZONE` | `UTC` | JVM report timezone |
| `METABASE_BIND_IP` / `METABASE_PORT` | `127.0.0.1` / `3002` | Host publish address of the UI |
| `METABASE_MEMORY` / `METABASE_CPUS` / `METABASE_PIDS` | `2g` / `2.0` / `1024` | Container limits; heap = 75% of memory |

Fixed in `.env` ("Container variables"): `MB_ANON_TRACKING_ENABLED=false`, `MB_CHECK_FOR_UPDATES=false`,
`MB_PASSWORD_COMPLEXITY=strong`, `MB_LOAD_SAMPLE_CONTENT=false`, `MB_ENABLE_PUBLIC_SHARING=false`. Settings given
as env are locked in the UI. SMTP/LDAP passwords: add a secret and the `*_FILE` variable (the entrypoint accepts
`MB_EMAIL_SMTP_USERNAME/PASSWORD_FILE`, `MB_LDAP_BIND_DN/PASSWORD_FILE`).

Secrets (dir 0700, files 0444, the container reads them as uid 2000):

| File | Used as | Notes |
|---|---|---|
| `../postgres/secrets/metabase_db_password` | `MB_DB_PASS_FILE` | Created by `../postgres/scripts/provision.sh secrets`; rotate = new file, `provision.sh apply`, `docker compose up -d --force-recreate` here |
| `secrets/metabase_encryption_secret_key` | `MB_ENCRYPTION_SECRET_KEY_FILE` | **Back it up with the dumps.** Rotate only with Metabase's `rotate-encryption-key` |
| `secrets/metabase_session_secret_key` | `MB_SESSION_SECRET_KEY_FILE` | Changing it logs everyone out |

## Operations

```bash
scripts/deploy.sh status                 # docker compose ps + /api/health ({"status":"ok"})
scripts/deploy.sh down                   # stop; the database stays in ../postgres
docker compose logs -f metabase
```

The healthcheck has `start_period: 5m` because upgrades run Liquibase migrations first.

## Backup and restore

The application database plus the encryption key is the whole state.

```bash
scripts/deploy.sh backup     # backups/metabase-<time>-<METABASE_VERSION>.dump (role metabase, checked with pg_restore --list)
```

Cron example (daily, 14 days kept on the host; copy the dumps and the key off the host):

```cron
15 2 * * * cd /srv/devops-stacks/metabase && scripts/deploy.sh backup >> backups/backup.log 2>&1 && find backups -name '*.dump' -mtime +14 -delete
```

`scripts/deploy.sh restore FILE` asks you to type `restore`, stops metabase, drops database `metabase` as the
PostgreSQL superuser, recreates it empty with `../postgres/scripts/provision.sh apply` (owner and grants as on a new
host), loads the dump as role `metabase` (`--no-owner --no-privileges --exit-on-error`) and starts metabase again.
The other databases on the shared server are not touched.

## Upgrade and rollback

```bash
scripts/deploy.sh backup
# .env: METABASE_VERSION=<new stable tag>; read the release notes (the migration is one way)
scripts/deploy.sh build && scripts/deploy.sh up
```

- Rebuild of the same version (monthly `apk upgrade`, plugins): `build` keeps the old image as `<tag>-previous`;
  rollback = `docker tag <image>-previous <image>` then `scripts/deploy.sh up`.
- `METABASE_VERSION` changed: put the previous version back, then `scripts/deploy.sh restore` the pre-upgrade dump.
  Changes made after the upgrade are lost.

`.deploy-history` records every `up` (time, version, image ID).

## Reverse proxy (OpenResty)

No `conf.d` file for Metabase exists in `../openresty` yet. Proposed `config/nginx/conf.d/metabase.conf` (the
hostname is a placeholder, same as `MB_SITE_URL`):

```nginx
server {
    listen 8080;
    server_name metabase.example.com;

    if ($allowed_ip = 0) {
        return 403;
    }

    location / {
        set $backend metabase:3000;
        proxy_pass http://$backend;
        include snippets/proxy-headers.conf;
        # Long-running queries, CSV/XLSX exports, CSV uploads.
        proxy_read_timeout 600s;
        client_max_body_size 50M;
        proxy_max_temp_file_size 0;
    }
}
```

## Images and CVEs

The image passed a
zero-tolerance Trivy gate on 2026-12-10 (0 vulnerabilities at any severity, OS and jar; `org.json` patched to
20260814 for CVE-2026-59171). `scripts/deploy.sh check` (run by `build` and `up`) applies the same gate here.

## Known limits

- One instance; the application database shares the single PostgreSQL server (no HA, see `../postgres/README.md`).
- Prometheus (monitor-lite) does not scrape Metabase: it is not on `devops-net`. The metrics port
  (`MB_PROMETHEUS_SERVER_PORT`) is therefore not enabled.
- Not verified on a Linux host, through OpenResty.

## Verification (2026-12-14, Docker 29.10.1 on macOS, throwaway containers, removed afterwards)

- `docker compose --env-file .env.example config --quiet`, `hadolint`, `shellcheck` (entrypoint, scripts): exit 0.
- Image built from `image/metabase.dockerfile`: Trivy 0 vulnerabilities (OS + jar), 0 secrets, 0 misconfigurations.
- PostgreSQL `18.7-alpine3.24` (SCRAM on socket and TCP) + the SQL of `../postgres/scripts/provision.sh`: role
  `metabase` logs in to database `metabase`. Metabase with this compose file's environment: `/api/health` ok after
  ~24 s, 204 tables migrated into `metabase`.
- `scripts/deploy.sh backup` (1.1 MB dump, `pg_restore --list` ok); the restore steps (dropdb as superuser,
  provision SQL, `pg_restore` as `metabase`) brought the database back to the dump (a table created after it was
  gone) and Metabase was healthy again. `scripts/check-postgres.sh`: four OK lines.
- Not run: `scripts/deploy.sh up/restore` as a whole (they call `docker compose` on `devops-net`).

## Own database

`scripts/init.sh --own-db` runs metabase with its own PostgreSQL (`compose.db.yml`, container `metabase-db`) instead of `../postgres`.
Moving existing data and rollback: `../README.md`, "One database per tool".
