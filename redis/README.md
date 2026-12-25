# valkey

Single-node Valkey 9 (RDB + AOF) and RedisInsight (optional, profile `insight`), run with Docker Compose on the
external network `devops-net`. Deployment environment: dev/UAT; security configuration follows production
standards (section "Security").

| Service | Image built from | Upstream (pinned by version, no digest) | User |
|---|---|---|---|
| `valkey` | `image/valkey.dockerfile` | `public.ecr.aws/valkey/valkey:9.2.2-alpine3.25` (core server, no search/json/timeseries/bloom modules) | `999:1000` (valkey) |
| `redisinsight` | `image/redisinsight.dockerfile` | `redis/redisinsight:3.10.2` | `1000:1000` (node) |

```
compose.yml            services, networks, volumes, secrets, limits, healthchecks, logging
.env.example           every configuration variable (no secrets)
config/valkey.conf      Valkey config, baked into the image
image/*.dockerfile     images + CVE fixes
image/bin/             entrypoints/healthcheck baked into the images
scripts/init.sh        first-time setup: .env + secret files from compose.yml
scripts/backup.sh      online backup (BGSAVE -> .rdb file + .sha256)
scripts/restore.sh     restore from an .rdb file
scripts/scan.sh        CVE scan of the images (trivy)
secrets/               passwords of the 3 ACL users + RedisInsight encryption key (never committed)
```

## First-time setup

1. Network (if it does not exist yet): `docker network create devops-net`
2. `.env`: `cp .env.example .env`, then adjust. Never put secrets in `.env`.
   Steps 2 and 3 in one command: `scripts/init.sh` (or `--dry-run`) creates `.env` and every secret file listed in
   `compose.yml`, never overwrites an existing file and checks existing secrets.
3. Secrets (base64 characters only, at least 16 characters; the entrypoint rejects anything else):

   ```bash
   mkdir -p secrets && chmod 700 secrets
   for f in valkey_password valkey_admin_password valkey_insight_password redisinsight_encryption_key; do
     [ -s "secrets/$f" ] || openssl rand -base64 32 | tr -d '\n' > "secrets/$f"
   done
   chmod 0444 secrets/*_password secrets/redisinsight_encryption_key   # containers run as uid 999 / 1000 and must read them
   ```

   | File | Used for |
   |---|---|
   | `valkey_password` | user `default`: applications (password-only AUTH) |
   | `valkey_admin_password` | user `admin`: operations, healthcheck, `scripts/backup.sh`/`restore.sh` |
   | `valkey_insight_password` | user `redisinsight`: RedisInsight |
   | `redisinsight_encryption_key` | encrypts the RedisInsight connections stored in its volume |

   The three passwords must differ (the entrypoint checks). The `secrets/` directory is `0700`, so other users on
   the host cannot read the files. The entrypoint writes only the **SHA-256 hashes** of the passwords to
   `/run/valkey/acl.conf` (tmpfs, `0600`), so no password shows up in `ps`, `/proc/<pid>/cmdline`, `docker inspect`,
   `ACL LIST` or `CONFIG GET`.

4. Linux host running production: set `vm.overcommit_memory = 1` (Valkey needs it when forking for BGSAVE/AOF
   rewrite; this sysctl cannot be set from a container):

   ```bash
   echo 'vm.overcommit_memory = 1' | sudo tee /etc/sysctl.d/90-valkey.conf && sudo sysctl --system
   ```

## Start / stop

```bash
docker compose build                              # builds with IMAGE_TAG from .env
docker compose up -d                              # valkey only
docker compose --profile insight up -d            # valkey + redisinsight (or COMPOSE_PROFILES=insight in .env)
docker compose ps                                 # wait for STATUS = healthy
docker compose logs -f valkey

docker compose stop                               # stop, keep containers + data
docker compose down                               # remove containers, KEEP volumes
```

On shutdown Valkey fsyncs the AOF and writes a final RDB snapshot (`stop_grace_period` 60s; raise it with
`VALKEY_STOP_GRACE_PERIOD` for large datasets). Do not use `docker compose down -v`: it deletes the data volumes.

## Configuration (`.env`)

| Variable | Default | Meaning |
|---|---|---|
| `IMAGE_REGISTRY` | `registry.example.com/devops` | Registry/repository prefix of the images: `registry.example.com/devops` |
| `IMAGE_TAG` | (required) | Stack version, used as the tag of both images: `v1.0.0`, bumped on every change |
| `COMPOSE_PROFILES` | (empty) | `insight` to also run RedisInsight |
| `VALKEY_BIND_IP` | `127.0.0.1` | Address published on the host |
| `VALKEY_PORT` | `7001` | Port Valkey listens on in the container **and** the port published on the host (1024-65535) |
| `VALKEY_MAXMEMORY` | (required) | Dataset memory cap, ~50–60% of `VALKEY_MEM_LIMIT` (fork uses copy-on-write) |
| `VALKEY_MAXMEMORY_POLICY` | `noeviction` | `noeviction` for a data store; `allkeys-lru`/`allkeys-lfu` when used as a cache |
| `VALKEY_LOGLEVEL` | `notice` | `debug`, `verbose`, `notice`, `warning` |
| `VALKEY_APP_ACL_RULES` | (empty = `~* &* +@all -@dangerous +info`) | Permissions of user `default` (apps), see "Security" |
| `REDISINSIGHT_ACL_RULES` | (empty = default of user `redisinsight`) | Permissions of user `redisinsight` (RedisInsight) |
| `VALKEY_PIDS_LIMIT` / `REDISINSIGHT_PIDS_LIMIT` | `512` / `256` | Process/thread limit |
| `VALKEY_MEM_LIMIT` / `VALKEY_CPUS` | (required) | Container resource limits |
| `VALKEY_STOP_GRACE_PERIOD` | `60s` | Time allowed for a clean shutdown |
| `VALKEY_HEALTH_*` | `10s/5s/5/30s` | Healthcheck interval / timeout / retries / start_period |
| `REDISINSIGHT_BIND_IP` / `REDISINSIGHT_PORT` | `127.0.0.1` / `5540` | UI published on the host |
| `REDISINSIGHT_PROXY_PATH` | (empty) | Path prefix behind a reverse proxy, e.g. `be/redis` |
| `REDISINSIGHT_ACCEPT_TERMS` | `false` | `true` = accept the EULA at startup. The pre-configured connection to Valkey is created only after the EULA is accepted |
| `REDISINSIGHT_REDIS_ALIAS` | `valkey` | Connection name shown in the UI |
| `REDISINSIGHT_MEM_LIMIT` / `REDISINSIGHT_CPUS` | `512m` / `0.5` | Resource limits |
| `LOG_MAX_SIZE` / `LOG_MAX_FILE` | `20m` / `5` | json-file log rotation per container |

Static Valkey configuration lives in `config/valkey.conf` (baked into the image: a config change = a new image tag).
Highlights: AOF `appendfsync everysec` + RDB snapshots, `protected-mode yes`, `DEBUG`, `MODULE LOAD` and runtime
changes to protected configs (`dir`, `dbfilename`...) disabled, lazyfree enabled.

`RI_TRUSTED_ORIGINS` does not exist in RedisInsight 3.10.2 (all `RI_*` variables in `dist/` were checked), so it is
not used.

Changing the port: edit `VALKEY_PORT` in `.env`, then `docker compose up -d` (no rebuild). Server, healthcheck,
published port, RedisInsight and the scripts all follow it; clients must use the new port. Edit the file, do not
`export VALKEY_PORT` in the shell: that changes the published port but not the port the server listens on.

## Ports and networks

| Service | Inside the network | On the host (default) |
|---|---|---|
| valkey | `valkey:7001` (`VALKEY_PORT`) on `valkey-net` and `devops-net` | `127.0.0.1:7001` |
| redisinsight | `redisinsight:5540` | `127.0.0.1:5540` |

- Apps on `devops-net` connect with `redis://:<valkey_password>@valkey:7001` (user `default`); no host port needed.
- Set `VALKEY_BIND_IP=0.0.0.0` only when clients outside the host need access, and restrict it with a firewall: this
  configuration has no TLS, so passwords travel in clear text.
- RedisInsight **has no login**: keep it on loopback and publish it through an authenticating reverse proxy
  (set `REDISINSIGHT_PROXY_PATH` to the proxy path). The openresty site `redis.example.com` currently only restricts by IP
  (`$backend_tools_ip`).

## Health / readiness checks

The `valkey` healthcheck (`valkey-healthcheck` in the image) authenticates with the secret, then sends `PING`; while
Valkey is loading the dataset it replies `LOADING`, so the container stays `starting` until the data is in memory.
RedisInsight uses `GET /api/health`.

```bash
docker compose ps                                                  # healthy
docker inspect -f '{{.State.Health.Status}}' valkey
docker compose exec valkey sh -c 'VALKEYCLI_AUTH=$(cat /run/secrets/valkey_admin_password) valkey-cli -p $VALKEY_PORT --user admin --no-auth-warning INFO persistence' \
  | grep -E 'aof_enabled|rdb_last_bgsave_status|aof_last_write_status'
docker compose exec valkey sh -c 'valkey-cli -p $VALKEY_PORT ping'                           # must return NOAUTH (password required)
```

## Security

ACL users (created by `image/bin/valkey-entrypoint.sh` on every start; `ACL SETUSER`/`ACL SAVE` are admin-only and
not written to a file, so a restart restores the intended configuration):

| User | Used by | Permissions (default) | Blocked |
|---|---|---|---|
| `default` | applications | `~* &* +@all -@dangerous +info` | admin (`CONFIG`, `ACL`, `BGSAVE`, `SHUTDOWN`, `MONITOR`, `REPLICAOF`...), `FLUSHALL`/`FLUSHDB`, `KEYS`, `SORT`, `MIGRATE`/`RESTORE`, `SWAPDB` |
| `redisinsight` | RedisInsight | like `default` + `CONFIG GET`, `SLOWLOG GET`, `CLIENT LIST` | as above (except those 3 read commands) |
| `admin` | operations, healthcheck, backup/restore | `+@all` | – |

- An app that needs a blocked command (e.g. `KEYS`): add it to `VALKEY_APP_ACL_RULES`, e.g.
  `~* &* +@all -@dangerous +info +keys`. Prefer `SCAN` over `KEYS`.
- The rule variables accept only `+cmd -cmd +@cat -@cat ~key %R~ %W~ &channel` and keywords such as `allkeys`.
  Passwords, `nopass`, `on/off`, `reset` and newlines (directive injection) are rejected; the container stops with
  a clear error.
- Hard-disabled in `valkey.conf`, even for `admin`: `DEBUG`, `MODULE LOAD`, runtime changes to protected configs
  (`dir`, `dbfilename`).
- RedisInsight connects as `redisinsight`; with `RI_DATABASE_MANAGEMENT=false` the UI/API cannot add or edit connections
  (HTTP 403), so RedisInsight cannot be used to probe other hosts/ports on its networks. The Profiler (`MONITOR`)
  is not available.
- Containers: read-only rootfs, `cap_drop: ALL`, `no-new-privileges`, non-root user, `pids_limit`, tmpfs
  `noexec,nosuid,nodev`, CPU/RAM limits.

Permission checks:

```bash
docker compose exec valkey sh -c 'VALKEYCLI_AUTH=$(cat /run/secrets/valkey_password) valkey-cli -p $VALKEY_PORT --no-auth-warning FLUSHALL'
# (error) NOPERM User default has no permissions to run the 'flushall' command
docker compose exec valkey sh -c 'VALKEYCLI_AUTH=$(cat /run/secrets/valkey_admin_password) valkey-cli -p $VALKEY_PORT --user admin --no-auth-warning ACL LIST'
# shows only #<sha256>, never the password
```

Rotating a password: write the new file in `secrets/`, then `docker compose up -d --force-recreate` (apps must
switch to the new password at the same time; RedisInsight rereads it when its container is recreated).

## Data and volumes

| Data | Volume → mount | Kind | Owner / mode |
|---|---|---|---|
| Valkey dataset (`appendonlydir/`, `dump.rdb`) | `valkey_valkey-data` → `/data` | Persistent, must be backed up | `999:1000`, files `0600` |
| RedisInsight internal DB (saved connections, encrypted passwords) | `valkey_redisinsight-data` → `/data` | Persistent, recreatable | `1000:1000` |
| `acl.conf` (ACL users, password hashes) | tmpfs `/run/valkey` (1 MiB) | Temporary, lost on stop | `999:1000`, `0700` |
| RedisInsight temp directory | tmpfs `/tmp` (64 MiB) | Temporary | `1000:1000`, `0700` |

The root filesystem of both containers is read-only; `cap_drop: ALL`, `no-new-privileges`. Losing the `valkey-data`
volume = losing the data: the AOF only protects against restarts/crashes (at most ~1 second of recent writes lost),
it is not a substitute for backups.

## Backup / restore

Suggested minimum (adjust to business needs): daily backup (RPO 24h; lower it by running more often), keep
7 daily + 4 weekly copies, copy off the host (object storage / another machine), rehearse a restore every quarter.

```bash
scripts/backup.sh                    # -> backups/valkey-<UTC>.rdb + .sha256, verified by valkey-check-rdb
scripts/backup.sh /srv/backup/valkey  # another directory
```

Backups run online (BGSAVE, Valkey keeps serving). Example daily cron at 02:00 keeping 14 days:

```cron
0 2 * * * cd /opt/redis && scripts/backup.sh /srv/backup/valkey && find /srv/backup/valkey -name 'valkey-*.rdb*' -mtime +14 -delete
```

Restore (causes downtime; the container must exist, i.e. `docker compose up` has run at least once):

```bash
scripts/restore.sh backups/valkey-<UTC>.rdb      # asks for confirmation, type "yes"
```

The script checks the `.sha256` and runs `valkey-check-rdb`, stops Valkey, moves the current data to
`/data/pre-restore-<UTC>/` (nothing is deleted), installs the backup as the **base of a fresh AOF**
(`appendonlydir/` + manifest), restarts, waits for healthy and compares the key count with the backup (fails if
Valkey started empty). Remove `pre-restore-*` by hand once the data is verified:

```bash
docker compose exec -u 0 valkey sh -c 'ls -d /data/pre-restore-*'   # inspect first, then rm -rf the exact directory
```

Why not just copy `dump.rdb`: with `appendonly yes` Valkey loads only the AOF. With no AOF present, Valkey creates an
**empty** AOF and ignores `dump.rdb` (then overwrites it on the next save). This was reproduced on Redis 8 during the 2026-12-10 drill.

Drill 2026-12-22 (Valkey 9.2.2, throwaway container on port 7055, same hardening options): wrote 1000 keys →
backup → deleted 3 keys, added a new key → restore → 1000/1000 keys, key added after the backup gone → wrote another
key and restarted: key still present.

## Migrating from the Redis stack

`v2.0.0` replaces Redis 8.12.2 (`v1.x`) with Valkey 9.2.2. Everything named `redis` changed: compose project,
container/hostname, network, volume, image, `REDIS_*` variables, secret files, and the port (6379 → 7001). The new
stack starts with an **empty** `valkey_valkey-data` volume; the old `redis_redis-data` volume is not touched.

- **Clients**: `redis:6379` → `valkey:7001`. The protocol and client libraries stay the same.
- **Modules**: the image has no JSON, search, time series or bloom commands (`JSON.*`, `FT.*`, `TS.*`, `BF.*`). Check
  that no app uses them (`MODULE LIST` does not tell: Redis 8 always loads them). `valkey/valkey-bundle` ships some.
- **Data**: Valkey refuses a Redis 8 RDB by default, so the backup is converted once with
  `rdb-version-check relaxed`. Tested with a plain string key only: a dump using module types or data types that
  exist only in Redis may fail to load. Rehearse with a copy of the real dump first.

Before updating the files, with the old stack running, stop the writers and take the last backup:

```bash
scripts/backup.sh                                  # -> backups/redis-<UTC>.rdb
docker compose --profile insight down              # keeps the volumes (never add -v)
mv .env .env.redis                                 # init.sh would keep the old RI_REDIS_HOST/IMAGE_TAG
```

Update the files, then:

```bash
# keep the current passwords (skip this block to generate new ones)
for f in password admin_password insight_password; do cp -p "secrets/redis_$f" "secrets/valkey_$f"; done
scripts/init.sh                                    # new .env; copy your custom values over from .env.redis
docker compose build && docker compose up -d       # empty Valkey

# convert the Redis dump (cache only? skip), then restore it
mkdir -p backups/convert && cp backups/redis-<UTC>.rdb backups/convert/dump.rdb
docker run --rm --network none --user "$(id -u):$(id -g)" -v "$PWD/backups/convert:/data" --entrypoint sh \
  "$(docker inspect -f '{{.Config.Image}}' valkey)" -c '
    valkey-server --port 0 --unixsocket /tmp/s --dir /data --rdb-version-check relaxed --save "" \
      --daemonize yes --logfile /tmp/l >/dev/null
    for i in $(seq 60); do valkey-cli -s /tmp/s ping 2>/dev/null | grep -q PONG && break; sleep 1; done
    valkey-cli -s /tmp/s dbsize && valkey-cli -s /tmp/s save || { cat /tmp/l; exit 1; }'
scripts/restore.sh backups/convert/dump.rdb        # compare the key count with dbsize above
```

Rollback: `docker compose down`, put back the previous files and `.env.redis` as `.env`, `docker compose up -d`: the
old volume still holds the data as of the shutdown (writes made to Valkey since then are lost).

## Image tagging and registry

- Upstream versions are pinned in the Dockerfiles (`ARG VALKEY_VERSION`, `ARG REDISINSIGHT_VERSION`), not in `.env`.
- Images: `${IMAGE_REGISTRY}/valkey:${IMAGE_TAG}` and `${IMAGE_REGISTRY}/redisinsight:${IMAGE_TAG}`,
  e.g. `registry.example.com/devops/valkey:v2.0.0`. Default `IMAGE_REGISTRY=registry.example.com/devops` (no local-only images).
  Publish with `docker login registry.example.com`, then `docker compose build && docker compose --profile insight push`.
- `IMAGE_TAG` follows semver, starting at `v1.0.0`, bumped on every change: patch (`v1.0.1`) for fixes/CVE patches,
  minor (`v1.1.0`) for config/feature changes, major (`v2.0.0`) for a Valkey major upgrade or incompatible change.
  Never rebuild an existing version: `apk upgrade` pulls the latest patches, so two builds of the same Dockerfile
  can differ, and the old version must stay intact for rollback.

| Version | Content |
|---|---|
| `v1.0.0` | Redis 8.12.2 + RedisInsight 3.10.2, CVE fixes, 3 ACL users, RedisInsight connection management locked, `pids_limit`, tmpfs `noexec` |
| `v2.0.0` | Redis replaced by Valkey 9.2.2 (no modules), configurable port `VALKEY_PORT` (default 7001), everything renamed `redis` → `valkey` |

## Upgrade and rollback

```bash
scripts/backup.sh                                  # always back up first
# edit the version ARG in image/*.dockerfile (or config/valkey.conf), bump IMAGE_TAG in .env
docker compose build && scripts/scan.sh           # see "Images and CVEs"
docker compose up -d                               # recreate containers with the new version
docker compose ps                                  # healthy
```

Rollback: set `IMAGE_TAG` back to the previous version (the old image stays in the registry), then
`docker compose up -d`. Data volumes are untouched. Limitation: you cannot roll back to a lower Valkey major/minor
once the new version has written RDB/AOF in a newer format (older Valkey cannot read it); in that case rollback =
old image + `scripts/restore.sh` with the backup taken before the upgrade.

## Images and CVEs

Scanned with `trivy` (DB 2026-12-10) through `scripts/scan.sh`:

```bash
scripts/scan.sh                 # HIGH,CRITICAL for every image in compose.yml; exit 1 on findings
scripts/scan.sh MEDIUM          # another severity
```

`trivy image` fails with `archive/tar: invalid tar header` on the redisinsight image when reading layers from
Docker's image store (containerd snapshotter; trivy 0.77.0 and `docker save` + `--input` fail too). The script
therefore scans the exported filesystem (`docker export` + `trivy rootfs`): it still reads the apk database and
`package.json` files, and on the upstream redisinsight image it gives the same result as a registry scan
(41 HIGH/CRITICAL).

| Image | Before (upstream) | After (`v1.0.0`) | Remaining |
|---|---|---|---|
| valkey | not scanned | **0 HIGH/CRITICAL** (`v2.0.0`, 2026-12-22) | – |
| redisinsight | 41 HIGH/CRITICAL (7 OS, 34 npm: cross-spawn CRITICAL, tar, undici, brace-expansion, engine.io, ws) | **0 HIGH/CRITICAL**, 5 MEDIUM | see below |

Fixes:
- **valkey**: `apk upgrade`.
- **redisinsight**: `apk upgrade` (busybox, openssl); npm/npx/corepack/yarn removed (unused by the app, they carry
  the tar/undici/brace-expansion CVEs); in-place replacement with patched releases of the same major (same
  dependency ranges, npm tarballs verified by `sha256`): ws 8.23.0, engine.io 6.6.13, cross-spawn 7.1.1, qs 6.16.1,
  @babel/runtime 7.29.17. Verified after patching: UI/API start, connect to Valkey, read the overview (version, key
  count).

The 5 remaining MEDIUM findings need a **major** upgrade, so they are not patched in place (likely to break the app):
`file-type` 16.5.4 (CVE-2026-31808, fixed in 21.x, ESM-only; via `nestjs-form-data`), `glob` 10.5.0 (CVE-2026-118773,
CVE-2026-144291, fixed in 13/14; via `typeorm`), `minimatch` 9.0.9 (CVE-2026-118764, CVE-2026-140006, fixed in 11;
via `typeorm`). Waiting for RedisInsight upstream; RedisInsight is only exposed on loopback/behind the proxy, so
exposure is low.

When upgrading an upstream version: build, rescan, and drop any patch line upstream already ships (the Dockerfile
documents each line).

## Known limitations

- Single node, no replica/Sentinel: losing the node = losing the service until restored. HA needs replicas +
  Sentinel (or Cluster).
- No TLS: use only on a trusted network; enable TLS (`tls-port`, certificates via secrets) if clients are off-host.
- One `default` user for every app: different apps share the same permissions. Per-app separation = add users in
  the entrypoint.
- RedisInsight has no login layer yet (only an IP allowlist in openresty).
- No metrics yet: add `redis_exporter` to the monitoring stack if alerting is needed (memory, evictions, persistence).
