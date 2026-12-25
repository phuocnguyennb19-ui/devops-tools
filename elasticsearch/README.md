# elasticsearch

> **Login is disabled** (`xpack.security.enabled: false` in `config/elasticsearch.yml`). Anyone who reaches port 9200
> or Kibana can read, change and delete everything. The users, roles, 401/403 checks and Kibana login described below
> apply only after setting it back to `true` and rebuilding. The secret files are still required at start, and clients
> that send a user and password keep working (credentials are ignored).
> Do not publish Kibana or 9200 without authentication in the reverse proxy.

Single-node Elasticsearch 9 (login off, file-realm users from secrets, snapshots to a local fs repository) and
Kibana (optional, profile `kibana`), run with Docker Compose on the external network `devops-net`. Deployment
environment: dev/UAT. Apart from the disabled login, configuration follows production standards (section "Security").

| Service | Image built from | Upstream (pinned by version, no digest) | User |
|---|---|---|---|
| `elasticsearch` | `image/elasticsearch.dockerfile` | `elasticsearch:9.5.7` (UBI 9) | `1000:0` (elasticsearch) |
| `kibana` | `image/kibana.dockerfile` | `kibana:9.5.7` (UBI 9) | `1000:0` (kibana) |

```
compose.yml                     services, networks, volumes, secrets, limits, healthchecks, logging
.env.example                    every configuration variable (no secrets)
config/elasticsearch.yml        Elasticsearch config, baked into the image
config/jvm.options.d/           JVM overrides for the read-only container (GC log to stderr, no heap dump)
config/kibana.yml               Kibana config, baked into the image (secrets are added at start)
image/*.dockerfile              images + CVE fixes
image/bin/                      entrypoints/healthchecks baked into the images
scripts/backup.sh               online snapshot + export of the repository (.tar.gz + .sha256)
scripts/restore.sh              restore a snapshot / import an exported repository
scripts/scan.sh                 CVE scan of the images (trivy)
scripts/init.sh                 first-time setup: .env + the four secret files (never overwrites)
secrets/                        passwords of the 3 users + Kibana encryption key (never committed)
```

## First-time setup

`scripts/init.sh` does steps 2 and 3 (never overwrites an existing file); step 4 stays manual on Linux.

1. Network (if it does not exist yet): `docker network create devops-net`
2. `.env`: `cp .env.example .env`, then adjust. Never put secrets in `.env`.
3. Secrets (base64 characters only, passwords at least 16 characters, the Kibana key at least 32; the entrypoints
   reject anything else):

   ```bash
   mkdir -p secrets && chmod 700 secrets
   for f in es_admin_password es_app_password es_kibana_password kibana_encryption_key; do
     [ -s "secrets/$f" ] || openssl rand -base64 32 | tr -d '\n' > "secrets/$f"
   done
   chmod 0444 secrets/es_* secrets/kibana_encryption_key   # containers run as uid 1000 and must read them
   ```

   | File | Used for |
   |---|---|
   | `es_admin_password` | user `admin` (role `superuser`): operators, Kibana login for admins, healthcheck, `scripts/backup.sh`/`restore.sh` |
   | `es_app_password` | user `app` (role `app_rw`): applications |
   | `es_kibana_password` | user `kibana-server` (role `kibana_system`): Kibana's own connection to Elasticsearch |
   | `kibana_encryption_key` | Kibana session cookies, encrypted saved objects (connectors, rules), reporting. **Back it up outside the host**: without it, encrypted saved objects in a restored `.kibana` cannot be decrypted |

   The three passwords must differ (the entrypoint checks). The `secrets/` directory is `0700`, so other users on
   the host cannot read the files. Only **bcrypt hashes** are stored (in `/run/elasticsearch/config/users`, tmpfs,
   `0600`); passwords reach `elasticsearch-users` and `curl` on stdin, so none shows up in `ps`, `docker inspect`
   or the environment.

4. Linux host running production: Elasticsearch maps index files into memory; raise the mmap limit (Docker Desktop
   already uses 262144). This sysctl cannot be set from a container:

   ```bash
   echo 'vm.max_map_count = 262144' | sudo tee /etc/sysctl.d/90-elasticsearch.conf && sudo sysctl --system
   ```

## Start / stop

```bash
docker compose build                              # builds with ELASTIC_VERSION from .env
docker compose up -d                              # elasticsearch only
docker compose --profile kibana up -d             # elasticsearch + kibana (or COMPOSE_PROFILES=kibana in .env)
docker compose ps                                 # wait for STATUS = healthy (ES ~30 s, Kibana ~40 s in the drill)
docker compose logs -f elasticsearch

docker compose stop                               # stop, keep containers + data
docker compose down                               # remove containers, KEEP volumes
```

On shutdown Elasticsearch flushes and closes its shards (`stop_grace_period` 120s; raise it with
`ES_STOP_GRACE_PERIOD` for large indices). Do not use `docker compose down -v`: it deletes the data and snapshot
volumes.

## Configuration (`.env`)

| Variable | Default | Meaning |
|---|---|---|
| `IMAGE_REGISTRY` | `registry.example.com/devops` | Registry/repository prefix of the images |
| `ELASTIC_VERSION` | (required) | Upstream version: FROM of both Dockerfiles and tag of both images (`9.5.7`). Kibana must match Elasticsearch |
| `COMPOSE_PROFILES` | (empty) | `kibana` to also run Kibana |
| `ES_BIND_IP` / `ES_PORT` | `127.0.0.1` / `9200` | Address/port published on the host |
| `ES_CLUSTER_NAME` | `elasticsearch` | Cluster name (`[a-z0-9_-]`) |
| `ES_HEAP_SIZE` | (required) | JVM heap, ~50% of `ES_MEM_LIMIT` (Lucene uses the rest through the page cache) |
| `ES_MEM_LIMIT` / `ES_CPUS` | (required) | Container resource limits |
| `ES_PIDS_LIMIT` | `1024` | Process/thread limit (every JVM thread counts; ~80–120 at rest) |
| `ES_ML_ENABLED` | `false` | Machine learning (native processes outside the heap) |
| `ES_APP_INDEX_PATTERNS` | (empty = `app-*`) | Indices user `app` may use, comma-separated; no pattern may start with `.` |
| `ES_APP_INDEX_PRIVILEGES` | (empty = `read,write,create_index,view_index_metadata`) | Index privileges of user `app`, from a fixed list (see `.env.example`) |
| `ES_STOP_GRACE_PERIOD` | `120s` | Time allowed for a clean shutdown |
| `ES_HEALTH_*` | `15s/5s/5/120s` | Healthcheck interval / timeout / retries / start_period |
| `KIBANA_BIND_IP` / `KIBANA_PORT` | `127.0.0.1` / `5601` | UI published on the host |
| `KIBANA_PUBLIC_BASE_URL` | (empty) | Public URL behind the reverse proxy (`server.publicBaseUrl`) |
| `KIBANA_BASE_PATH` / `KIBANA_REWRITE_BASE_PATH` | (empty) / `false` | Path prefix behind a proxy, e.g. `/be/kibana`; `true` = Kibana serves under it, `false` = the proxy strips it |
| `KIBANA_LOG_LEVEL` | `info` | `logging.root.level` |
| `KIBANA_HEAP_MB` | `1024` | Node.js heap (`--max-old-space-size`), under `KIBANA_MEM_LIMIT` |
| `KIBANA_MEM_LIMIT` / `KIBANA_CPUS` / `KIBANA_PIDS_LIMIT` | `2g` / `1.0` / `512` | Resource limits |
| `KIBANA_HEALTH_*` | `15s/5s/5/180s` | Healthcheck interval / timeout / retries / start_period |
| `LOG_MAX_SIZE` / `LOG_MAX_FILE` | `20m` / `5` | json-file log rotation per container |

Static configuration lives in `config/` (baked into the image: a config change = a rebuild, see "Image tagging").
Highlights: `discovery.type: single-node`, security on with enrollment off, `bootstrap.memory_lock` (compose sets
`memlock` unlimited), `action.destructive_requires_name`, GeoIP downloader off, Kibana telemetry and news feed off,
Kibana sessions 1 h idle / 24 h max.

Single node: an index that asks for replicas stays **yellow** (the healthcheck accepts yellow). Create application
indices / index templates with `"number_of_replicas": 0`.

## Ports and networks

| Service | Inside the network | On the host (default) |
|---|---|---|
| elasticsearch | `http://elasticsearch:9200` on `es-net` and `devops-net` | `127.0.0.1:9200` |
| kibana | `http://kibana:5601` | `127.0.0.1:5601` |

- Apps on `devops-net` connect to `http://elasticsearch:9200` with user `app` and `secrets/es_app_password`.
- The transport port 9300 is never published.
- Set `ES_BIND_IP=0.0.0.0` only when clients outside the host need access, and restrict it with a firewall: this
  configuration has no TLS, so passwords travel in clear text.
- Kibana has its own login (Elasticsearch users). Still keep it on loopback and publish it through the reverse proxy
  with TLS; set `KIBANA_PUBLIC_BASE_URL` (and `KIBANA_BASE_PATH` for a path prefix).

## Health / readiness checks

`elasticsearch-healthcheck` authenticates as `admin` (password on curl's stdin) and requires cluster status
`green` or `yellow`; it stays unhealthy while primaries are still recovering (red). `kibana-healthcheck` requires
`"level":"available"` from the unauthenticated `/api/status` (which returns only the overall level).

```bash
docker compose ps                                                  # healthy
docker compose exec elasticsearch bash -c 'printf "user = \"admin:%s\"\n" "$(</run/secrets/es_admin_password)" \
  | curl -s -K - "http://127.0.0.1:9200/_cluster/health?pretty"'
curl -s -o /dev/null -w '%{http_code}\n' http://127.0.0.1:9200/     # 200 while login is off, 401 when security is on
```

Expected warnings in the Elasticsearch log, harmless here: `Transport SSL must be enabled if security is enabled`
(single node, transport never leaves the container) and `Failed to load native library: jansi` (terminal colours of
the launcher; `/tmp` is `noexec`).

## Security

Users (written by `image/bin/elasticsearch-entrypoint.sh` on every start into the file realm on a tmpfs; a restart
always restores this set):

| User | Used by | Role | Can |
|---|---|---|---|
| `admin` | operators, healthcheck, backup/restore, Kibana admin login | `superuser` | everything |
| `app` | applications | `app_rw` | `ES_APP_INDEX_PRIVILEGES` on `ES_APP_INDEX_PATTERNS`, cluster `monitor` (read-only cluster info). No other index, no system index, no delete of an index (unless `delete_index` is granted), no security/settings changes |
| `kibana-server` | Kibana server | `kibana_system` | what the Kibana server needs; not for people |

- The built-in `elastic` user has no password (no `ELASTIC_PASSWORD`, no bootstrap password): nobody can log in as it.
  Users and roles created in Kibana go to the native realm (stored in `.security`, included in snapshots).
- The variables `ES_APP_INDEX_PATTERNS` / `ES_APP_INDEX_PRIVILEGES` are validated item by item (patterns
  `[a-z0-9*][a-z0-9_*+-]*`, privileges from a fixed list); anything else (quotes, YAML, dot patterns, `all`) stops
  the container with a clear error. Several apps with separate rights = add users/roles in the entrypoint.
- Kibana's Elasticsearch password and its three encryption keys (derived from `kibana_encryption_key`, one per
  purpose) are written only to `/run/kibana/config/kibana.yml` (tmpfs, `0600`), never to the environment.
- Containers: read-only rootfs, `cap_drop: ALL`, `no-new-privileges`, non-root user, `pids_limit`, tmpfs
  `noexec,nosuid,nodev`, CPU/RAM limits.
- No security audit log: it needs a Platinum license (on Basic, Elasticsearch disables it). Watcher is also
  unavailable on Basic.

Permission checks (verified in the drill):

```bash
docker compose exec elasticsearch bash -c 'printf "user = \"app:%s\"\n" "$(</run/secrets/es_app_password)" \
  | curl -s -K - -o /dev/null -w "%{http_code}\n" -X PUT http://127.0.0.1:9200/other-index'   # 403
docker compose exec elasticsearch bash -c 'printf "user = \"app:%s\"\n" "$(</run/secrets/es_app_password)" \
  | curl -s -K - -o /dev/null -w "%{http_code}\n" http://127.0.0.1:9200/.security/_search'   # 403
```

Rotating a password: write the new file in `secrets/`, then `docker compose up -d --force-recreate` (apps must
switch to the new password at the same time). Verified: after recreating, the old `app` password gets 401 and the
new one 200. Do not rotate `kibana_encryption_key` casually: encrypted saved objects become unreadable.

## Data and volumes

| Data | Volume → mount | Kind | Owner / mode |
|---|---|---|---|
| Indices, cluster state | `elasticsearch_es-data` → `/usr/share/elasticsearch/data` | Persistent, must be backed up | `1000:0` |
| Snapshot repository | `elasticsearch_es-snapshots` → `/usr/share/elasticsearch/snapshots` | Persistent; copy off the host with `backup.sh` | `1000:0`, `0770` |
| Kibana data (UUID, temp) | `elasticsearch_kibana-data` → `/usr/share/kibana/data` | Persistent, recreatable | `1000:0` |
| ES runtime config (users, roles, keystore) | tmpfs `/run/elasticsearch` (16 MiB) | Temporary, rebuilt on start | `1000:0`, `0700` |
| Kibana runtime config | tmpfs `/run/kibana` (1 MiB) | Temporary, rebuilt on start | `1000:0`, `0700` |
| JVM / Node temp | tmpfs `/tmp` (256 MiB each) | Temporary | `1000:0`, `0700` |

Kibana keeps its saved objects (dashboards, data views...) in Elasticsearch system indices, so they are part of the
Elasticsearch backup. The snapshot repository lives on the same host as the data: it protects against mistakes and
corruption, not against losing the host; copy the exported archives elsewhere.

## Backup / restore

Suggested minimum (adjust to business needs): daily backup (RPO 24h), keep 14 snapshots, copy the exported archive
off the host, rehearse a restore every quarter.

```bash
scripts/backup.sh                                 # snapshot snap-<UTC> + backups/es-snapshots-<UTC>.tar.gz + .sha256
ES_SNAPSHOT_KEEP=14 scripts/backup.sh /srv/backup/elasticsearch   # also prune to the newest 14 snap-*
```

A snapshot contains every index and data stream, the cluster state (templates, ILM policies, persistent settings)
and all feature states (Kibana saved objects, native users...). It runs online. Snapshots are incremental; the
exported archive is the whole repository (all snapshots still in it), so prune with `ES_SNAPSHOT_KEEP`. Example
daily cron at 02:00:

```cron
0 2 * * * cd /opt/elasticsearch && ES_SNAPSHOT_KEEP=14 scripts/backup.sh /srv/backup/elasticsearch && find /srv/backup/elasticsearch -name 'es-snapshots-*' -mtime +14 -delete
```

Restore (indices being restored are unavailable for seconds to minutes; Kibana is stopped meanwhile and started again
however the script ends):

```bash
scripts/restore.sh latest                         # newest successful snap-*, asks for confirmation ("yes")
scripts/restore.sh snap-20261210t092150z          # a given snapshot (list: see below)
docker compose exec elasticsearch bash -c 'printf "user = \"admin:%s\"\n" "$(</run/secrets/es_admin_password)" \
  | curl -s -K - "http://127.0.0.1:9200/_cat/snapshots/backup?v"'
```

The script registers the repository, checks the snapshot is `SUCCESS`, takes a **safety snapshot
`pre-restore-<UTC>`** of the current cluster and continues only if it fully succeeded, deletes (by explicit name) only
the non-system indices and data streams that the snapshot will bring back, restores (`*,-.*` + cluster state + all
feature states; system indices are replaced through their feature states), and waits for yellow/green. Indices
created after the snapshot are kept. `pre-restore-*` snapshots are never pruned automatically; delete them once the
data is verified:

```bash
docker compose exec elasticsearch bash -c 'printf "user = \"admin:%s\"\n" "$(</run/secrets/es_admin_password)" \
  | curl -s -K - -X DELETE "http://127.0.0.1:9200/_snapshot/backup/pre-restore-<UTC>"'
```

New host / lost snapshot volume: start the stack (empty volumes), then

```bash
scripts/restore.sh --import backups/es-snapshots-<UTC>.tar.gz   # checks .sha256; refuses a non-empty repository
scripts/restore.sh latest
```

Drill 2026-12-10 (throwaway containers, same images and hardening options as compose): 101 docs in `app-test`, 50 in
data stream `drill-ds`, one Kibana data view → backup → deleted 50 docs, added a doc to `drill-ds`, created index
`app-new`, deleted the data view → `restore.sh latest` → `app-test` 101, `drill-ds` 50, data view back, `app-new`
kept, Kibana healthy again. Then on a fresh Elasticsearch with empty volumes: `--import` of the archive (second
import refused) → restore → 101 / 50 docs and the Kibana saved objects present. `ES_SNAPSHOT_KEEP=1` deleted the
older `snap-*` and kept every `pre-restore-*`. Two problems found and fixed during the drill: hidden data streams
(`ilm-history-7`) must be part of the conflict check, and a failed restore must not leave Kibana stopped.

## Image tagging and registry

- Upstream versions: `ELASTIC_VERSION` in `.env` (build arg, also the default `ARG` in both Dockerfiles).
- Images: `${IMAGE_REGISTRY}/elasticsearch:${ELASTIC_VERSION}` and `${IMAGE_REGISTRY}/kibana:${ELASTIC_VERSION}`,
  e.g. `registry.example.com/devops/elasticsearch:9.5.7`. Publish with `docker login registry.example.com`, then
  `docker compose build && docker compose --profile kibana push`.
- The tag is the upstream version, so a rebuild of the same version (OS patches, a patched jar/npm package, a config
  change) reuses the tag. Keep the image it replaces as `<tag>-previous` first, so it can be rolled back:

  ```bash
  for svc in elasticsearch kibana; do
    img="registry.example.com/devops/$svc:9.5.7"
    docker image inspect "$img" >/dev/null 2>&1 && docker tag "$img" "$img-previous"
  done
  docker compose --profile kibana build
  ```

- Build on the architecture of the target host (the drill images were built on arm64); for an amd64 server from an
  arm64 laptop use `docker buildx build --platform linux/amd64`.

## Upgrade and rollback

```bash
scripts/backup.sh                                  # always back up first
# set ELASTIC_VERSION in .env (and the ARG default in image/*.dockerfile); re-check every patch line in the
# Dockerfiles: drop the ones upstream already ships, re-verify the rest
docker compose --profile kibana build && scripts/scan.sh
docker compose --profile kibana up -d              # recreate containers with the new version
docker compose ps                                  # healthy
```

Rollback of a rebuild of the same version: `docker tag <image>-previous <image>` for each image, then
`docker compose --profile kibana up -d --force-recreate`. Rollback of a version change: put the previous
`ELASTIC_VERSION` back, `docker compose --profile kibana up -d`. Limitation: Elasticsearch cannot start on data
written by a newer version, and Kibana migrates its saved objects on upgrade; after an upgrade has started, rollback
= old version + **empty volumes** + `scripts/restore.sh --import` of the archive taken before the upgrade.

## Images and CVEs

Scanned with `trivy` (DB 2026-12-10) through `scripts/scan.sh` (`trivy image`):

```bash
scripts/scan.sh                 # HIGH,CRITICAL for every image in compose.yml; exit 1 on findings
scripts/scan.sh MEDIUM          # another severity
```

| Image | Before (upstream 9.5.7) | After | Remaining HIGH/CRITICAL |
|---|---|---|---|
| elasticsearch | 10 HIGH (2 OS, 8 jar) | **2 HIGH** | openssl-libs CVE-2026-107494, CVE-2026-124709: no fixed package from Red Hat yet |
| kibana | 1 CRITICAL + 33 HIGH (6 OS, 28 npm) | **0 CRITICAL, 27 HIGH** | 6 OS without a Red Hat fix (openssl-libs, expat, python3-pip-wheel); 21 in `tar` 7.5.24, fixed only in tar 8.x |

Fixes:
- **elasticsearch**: `microdnf upgrade`; modules `esql-datasource-iceberg` and `esql-datasource-gcs` removed
  (ES|QL external data sources: shaded jackson/guava with CVEs, nothing extends them); guava 32.0.1 → 33.7.2 and
  failureaccess 1.0.1 → 1.0.3 in `x-pack-identity-provider` and `x-pack-watcher`; owasp-java-html-sanitizer
  20211018.2 → 20260101.1 (+ its shims) in `x-pack-watcher`. Jars from Maven Central, checked by sha256 (and
  Maven's sha1). Verified: node starts, every remaining module loads, security/indexing/search/snapshots work.
- **kibana**: `microdnf upgrade`; in-place replacement with patched releases of the same major (npm tarballs checked
  by sha256): cross-spawn 7.1.1 (the CRITICAL), dompurify 3.5.0, minimatch 11.0.7 (+ @isaacs/nonrecursive-glob-match
  1.1.0), ws 8.23.0, tar 7.5.24. Verified after patching: every module loads, login, data views, restore of saved
  objects, `tar.list()` / `tar.Header` (the API Fleet and observability onboarding use).

Not fixed, on purpose:
- **tar 8.x** (21 CVEs): its `tar.list()` no longer returns a stream, which breaks Fleet's package extraction
  (tested). Wait for Kibana upstream. Exposure: only Fleet package install/upload by privileged Kibana users and
  observability onboarding.
- **python3 / expat**: cannot be removed (`nss` → `crypto-policies-scripts` needs python3, and python3-libs needs
  python3-pip-wheel). Kibana never runs Python.
- OS packages marked "no fix" by trivy disappear with `microdnf upgrade` once Red Hat publishes the fix: rebuild then.

## Known limitations

- Single node, no replica: losing the node = losing the service until restored. HA needs 3 nodes with transport TLS.
- No TLS on HTTP: use only on a trusted network; enable `xpack.security.http.ssl` (certificates via secrets) if
  clients are off-host.
- One `app` user for every application. Per-app separation = add users/roles in the entrypoint.
- Basic license: no audit log, no Watcher, no field/document-level security.
- Kibana PDF/PNG reports (headless browser) were not tested in the read-only, `noexec` container; expect them to
  need extra work. CSV export was not tested either.
- No metrics/alerting yet: add `elasticsearch_exporter` to the monitoring stack if needed (heap, disk watermarks,
  cluster status).
