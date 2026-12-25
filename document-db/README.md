# documentdb-stack

MongoDB 7 replica set (primary, secondary, arbiter), the local stand-in for AWS DocumentDB (MongoDB wire
protocol), plus Compass Web, run with Docker Compose on the external network `devops-net`. Images built from `image/`, settings in
`.env` (`env_file`), every password, key and certificate in `secrets/`.

Scope: Compass behind `../openresty` (`mongo.example.com`), with a production-grade **security**
configuration. It is not a production HA database: see "Known limits".

| Service | Image built from | Upstream (pinned by version, no digest) |
|---|---|---|
| `documentdb-primary`, `documentdb-secondary`, `documentdb-arbiter`, `documentdb-init` | `image/mongo.dockerfile` | `mongo:7.0.50-jammy` |
| `documentdb-compass` | `image/compass-web.dockerfile` | `haohanyang/compass-web:0.5.2` |

Images are tagged `${IMAGE_REGISTRY}/documentdb:${DOCUMENTDB_STACK_TAG}` and
`${IMAGE_REGISTRY}/compass-web:${DOCUMENTDB_STACK_TAG}` (publish with `docker compose push`). Upstream versions live
in the Dockerfiles (`ARG MONGO_VERSION`, `ARG COMPASS_WEB_VERSION`), not in `.env`.

| Container | Role | Port (host, loopback by default) |
|---|---|---|
| `documentdb-primary` | data, priority 2 | `${DOCUMENTDB_PRIMARY_PORT}` (27017, TLS) |
| `documentdb-secondary` | data, priority 1; source of backups | `${DOCUMENTDB_SECONDARY_PORT}` (27018, TLS) |
| `documentdb-arbiter` | vote only, no data | not published |
| `documentdb-init` | one-shot on every `up`: `rs.initiate`, users `compass` and `backup` | – |
| `documentdb-compass` | Compass Web UI | `${COMPASS_PORT}` (8081); `../openresty` site `mongo.example.com` |

## First-time setup

```bash
docker network create devops-net     # once per host
scripts/init.sh                        # .env from .env.example + every missing file in secrets/
docker compose build
docker compose up -d
docker compose ps -a                   # 3 nodes + compass "healthy", documentdb-init "Exited (0)"
docker compose logs documentdb-init    # "replica set rs0 initiated", "user compass created", "user backup created"
```

`scripts/init.sh` never overwrites an existing file and never prints a value. It creates:

| File | Used by |
|---|---|
| `secrets/documentdb_keyfile` | internal auth between the three nodes (copied to a 0400 tmpfs file at start) |
| `secrets/tls/ca.key`, `secrets/tls/ca.pem` | stack CA, 10 years; `ca.key` (0400) stays on the host and is never mounted |
| `secrets/documentdb_tls_ca` | CA certificate for the nodes and every client |
| `secrets/documentdb_tls_server` | key + certificate of every node, 397 days, SAN `documentdb-{primary,secondary,arbiter}`, `localhost`, `127.0.0.1` (+ `DOCUMENTDB_TLS_EXTRA_SAN`) |
| `secrets/documentdb_root_password` | root user `DOCUMENTDB_ROOT_USER` (default `admin`) |
| `secrets/documentdb_compass_password` | MongoDB user `compass` (Compass Web) |
| `secrets/documentdb_backup_password` | MongoDB user `backup` (`scripts/backup.sh`) |
| `secrets/documentdb_peerdb_password` | MongoDB user `DOCUMENTDB_PEERDB_USER` (default `peerdb`, read-only), PeerDB source |
| `secrets/compass_basic_auth_password` | Compass Web login, user `COMPASS_BASIC_AUTH_USER` |
| `secrets/compass_session_secret` | Compass Web session cookie (OIDC) |
| `secrets/compass_oidc_client_secret` | empty; the Keycloak client secret when OIDC is on |

`.env` feeds compose interpolation and every container (`env_file`, visible in `docker inspect`): keep secrets out of it.

### Rotation

- `compass` / `backup` passwords: replace the file, then `docker compose up -d --force-recreate documentdb-init
  documentdb-compass` (documentdb-init resets the password from the file).
- PeerDB password: replace `secrets/documentdb_peerdb_password`, `docker compose up -d --force-recreate --no-deps
  documentdb-init`, then update the peer in PeerDB.
- Root password: applied only on the primary's first start. Change it with `db.changeUserPassword` (prompted
  password), then update the file.
- Server certificate (397 days; `init.sh` warns 30 days before expiry): `rm secrets/documentdb_tls_server &&
  scripts/init.sh && docker compose up -d --force-recreate`.
- Keyfile: needs a rolling procedure with both keys (MongoDB docs "Rotate Keys for Replica Sets"); not scripted.

## Build, check, deploy

```bash
docker compose --env-file .env.example config --quiet        # render
hadolint image/*.dockerfile
shellcheck image/bin/*.sh scripts/*.sh
docker compose build                                          # uses DOCUMENTDB_STACK_TAG from .env
for s in documentdb compass-web; do
  trivy image -q --scanners vuln --severity HIGH,CRITICAL --ignore-unfixed --ignorefile .trivyignore.yaml \
    --exit-code 1 registry.example.com/devops/$s:$DOCUMENTDB_STACK_TAG
done
docker compose up -d
docker compose ps -a
```

Use a new tag for every build (`YYYY.MM.DD-N`): `apt-get upgrade` pulls the latest patches, so two builds with the
same tag can differ.

## Connect

TLS is optional for clients (`preferTLS`): plaintext connections are accepted, without `tls`/`tlsCAFile` in the URI.
Clients that use TLS trust `secrets/documentdb_tls_ca` and log in with SCRAM.

- From containers on `devops-net` (mount the CA file):
  `mongodb://<user>:<password>@documentdb-primary:27017,documentdb-secondary:27017/<db>?replicaSet=rs0&authSource=admin&tls=true&tlsCAFile=<ca path>`
- From the host: only a direct connection works (the members advertise container names):
  `mongosh "mongodb://127.0.0.1:27017/?directConnection=true&tls=true&tlsCAFile=secrets/documentdb_tls_ca" -u admin --authenticationDatabase admin`
  (prompts for the password).

Create one user per application instead of using root (the password is prompted, never on a command line):

```bash
docker exec -it documentdb-primary mongosh --quiet --tls --tlsCAFile /run/secrets/documentdb_tls_ca --host localhost \
  -u admin --authenticationDatabase admin --eval '
  db.getSiblingDB("admin").createUser({ user: "app", pwd: passwordPrompt(), roles: [{ role: "readWrite", db: "app" }] })'
```

### Without authentication (local only)

`compose.noauth.yml` turns off MongoDB access control. Never use it on UAT or production: anyone who can reach port
27017, including every container on `devops-net`, can read, write and drop everything. The host ports are forced to
127.0.0.1. The Compass Web login is not affected.

```bash
docker compose -f compose.yml -f compose.noauth.yml up -d    # off
mongosh "mongodb://127.0.0.1:27017/?directConnection=true"   # no user, no password
docker compose up -d                                         # on again (recreates the nodes, data and users are kept)
```

## Compass Web

Behind `../openresty` (`mongo.example.com`): Cloudflare TLS + WAF, the tools IP allow-list and the global rate limit apply
before Compass. Compass connects as `compass` with `COMPASS_ACCESS=read` (`readAnyDatabase`, `clusterMonitor`)
by default; `readwrite` adds `readWriteAnyDatabase` and `dbAdminAnyDatabase`. Users cannot add connections, the
shell and GenAI are off.

### Compass login with Keycloak (recommended over basic auth)

1. In `../keycloak`, create a confidential OIDC client (e.g. `compass-web`, standard flow, PKCE S256), valid
   redirect URI `https://mongo.example.com/auth/callback`, and a group/role for allowed users.
2. Paste its client secret into `secrets/compass_oidc_client_secret` (keep 0444, the directory is 0700).
3. In `.env`: `COMPASS_OIDC_ISSUER=https://id.example.com/realms/<realm>`, `COMPASS_OIDC_CLIENT_ID=compass-web`,
   `COMPASS_OIDC_REDIRECT_URI=https://mongo.example.com/auth/callback`, `COMPASS_OIDC_ALLOWED_GROUPS=<group>`.
4. `docker compose up -d --force-recreate documentdb-compass`. Basic auth is turned off while OIDC is set.

## Backup and restore

```bash
scripts/backup.sh                       # -> backups/documentdb-<UTC>.archive.gz + .sha256 (mongodump --oplog, from the secondary)
scripts/restore.sh backups/<file>.archive.gz            # merge into the running set (asks for confirmation)
scripts/restore.sh backups/<file>.archive.gz --drop     # DESTRUCTIVE: drops each collection in the backup first
docker compose up -d --force-recreate documentdb-init   # after a restore: service users back to secrets/
```

The backup runs as `backup` (built-in role `backup` only), consistent to a point in time (`--oplog`), while the
primary keeps serving. Schedule it from cron on the host and copy `backups/` off the host: a backup on the same disk
does not survive the loss of the host. Test a restore against a scratch stack before relying on it.

## Rollback

Set `DOCUMENTDB_STACK_TAG` back to the previous tag (the old images are still local), then `docker compose up -d`.
Data lives in the volumes `documentdb-stack_documentdb-{primary,secondary,arbiter}-data` and is not touched.
Never move more than one major version at a time, and only after `setFeatureCompatibilityVersion`; going back a
major needs the FCV lowered first.

## Hardening

- mongod: uid 999 from the start (gosu removed), `cap_drop: ALL`, `no-new-privileges`, read-only root filesystem
  with tmpfs for `/tmp`, `/run/documentdb`, `/data/configdb`; memory limit without swap, pids and nofile limits.
- Transport: `preferTLS` on every node: TLS between members, optional for clients (plaintext accepted); TLS key and keyfile copied to 0400
  files at start, the CA private key never leaves the host.
- Authentication: keyFile between members, SCRAM for clients; root created through
  `MONGO_INITDB_ROOT_PASSWORD_FILE`; Compass passwords injected by its entrypoint. No secret shows up in
  `docker inspect` or on a command line.
- Least privilege: applications get their own users; `compass` is read-only by default; `backup` has only
  `backup`; root is used only by documentdb-init and restore.
- Exposure: ports on loopback, arbiter unpublished, Compass only through OpenResty (IP allow-list + Cloudflare).
- Compass Web: no user-defined connections, no shell, no GenAI; OIDC via Keycloak supported. Its `/mongo`
  websocket proxy is patched to reach only the hosts of its connection string (see "Images and CVEs"), and it
  verifies the nodes' TLS certificates against the stack CA (`NODE_EXTRA_CA_CERTS`).
- Log rotation on every container.

## Images and CVEs

- **documentdb** (`image/mongo.dockerfile`): `apt-get upgrade`; `gosu` removed (Go stdlib CVEs; never called
  because the container does not start as root); `js-yaml` 3.13.1 → 3.15.2 (CVE-2026-59869, CVE-2026-84375,
  GHSA-5p4m-2wfm-xmqj); MongoDB Database Tools 100.20.1 rebuilt from the same tag with `golang.org/x/net`
  0.61.0 → 0.62.0 (CVE-2026-78661), static (`CGO_ENABLED=0`): no Kerberos/GSSAPI in mongodump & co.
- **compass-web** (`image/compass-web.dockerfile`): `apt-get upgrade`; npm, npx, corepack, yarn removed;
  `cross-spawn` 7.0.6 → 7.1.1, `ws` 8.22.1 → 8.23.0, `@fastify/static` 8.3.0 → 10.1.1 (compass-web only passes
  `root`/`prefix`, unchanged in v10).
- **compass-web security patch** (`image/patches/compass-ws-allowlist.js`): upstream 0.5.2 proxies the browser's
  database traffic through the `/mongo` websocket to **any** host:port the browser asks for, with client-chosen
  TLS options. Verified 2026-12-12: a logged-in user could open sockets to `redis:6379` and `openresty:8080` (SSRF
  to every service on `devops-net`). The patch allows only the host:port pairs of `CW_MONGO_URI` and ignores
  client socket/TLS options; the build fails if the upstream code changes. Report it upstream and drop the patch
  once fixed there.
- **Accepted** (`.trivyignore.yaml`, review by 2027-03-31): `mongodb` driver 6.22.0 in compass-web,
  CVE-2026-126837 (CRITICAL), fixed only in driver 7.x. It affects `mongodb+srv://` SRV discovery only; Compass
  uses a fixed `mongodb://` URI and the proxy allow-list above stops any other target.

Scan 2026-12-12, tag `2026.12.12-4` (`trivy image --severity HIGH,CRITICAL --ignore-unfixed`):

| Image | Before (upstream + apt upgrade, tag `-1`) | After (`-4`) |
|---|---|---|
| documentdb | 4 (js-yaml ×3, x/net in the 8 tools) | **0** |
| compass-web | 6 (incl. 2 CRITICAL) | **0** with `.trivyignore.yaml` (1 accepted, see above) |

Unfixed findings (no upstream fix yet) are not counted; rescan on every new tag.

## Test results (local Docker Desktop, 2026-12-12, tag `2026.12.12-4`)

| Area | Checks | Result |
|---|---|---|
| Replica set | 1 PRIMARY, 1 SECONDARY, 1 ARBITER; documentdb-init idempotent | pass |
| Transport (tested with `requireTLS`, before the switch to `preferTLS`) | plaintext rejected; TLS without the stack CA rejected; wrong host name (SAN) rejected; TLS 1.3 negotiated | pass |
| AuthN/AuthZ | unauthenticated and wrong-password access rejected; `compass` (read) reads, cannot write or create users; `backup` cannot write or shut down | pass |
| Secrets | no password in `docker inspect` or process command lines; keyfile/TLS key 0400 uid 999; CA key not mounted | pass |
| Hardening | all containers non-root, read-only, `cap_drop: ALL`, `no-new-privileges`, limits; ports on 127.0.0.1 only | pass |
| Compass | 401 without / with wrong login, 200 with login, `/healthz` 200, path traversal 403, DB password not returned by its API; proxy reaches primary and secondary over verified TLS; redis, openresty, arbiter, other ports, internet and malformed requests rejected (1008) | pass |
| Failover | primary stopped → secondary PRIMARY, writes accepted (~16 s incl. container stop); primary restarted → PRIMARY again after 4 s, no data lost | pass |
| Backup/restore | `backup.sh` → archive + sha256; collection dropped; `restore.sh` restored 1007 documents + indexes, counts identical; refuses without confirmation and with a corrupted file | pass |
| Through `../openresty` (`mongo.example.com`) | non-allow-listed client → 403 before Compass; openresty → `documentdb-compass:8080` reachable, `/` 401 without login, `/healthz` 200 | pass |
| Full re-run after `--force-recreate` (second pass, same day) | static checks, fresh unpack of `devops-stacks-setup.sh` + `init.sh`, trivy, 29 security checks, 9 proxy probes, failover (17 s) + failback, backup/restore of 2011 documents | pass |

## Known limits

- One host: the replica set survives a crashed `mongod`, not the loss of the host. HA needs the three members on
  separate hosts (or AWS DocumentDB). With one data node down, writes with `w: "majority"` stall.
- No audit log: `auditLog` is MongoDB Enterprise only. Authentication successes and failures are in the mongod
  log (`docker compose logs`), which should be shipped to `../monitor` (Loki).
- No metrics exporter yet: add a MongoDB exporter to `../monitor` for alerts on replication lag and elections.
- Backups stay on the host until copied off by a job you schedule.
- Behaviour differs from AWS DocumentDB in places (unsupported operators, index types, transaction limits): test
  against the real service before production.

## Configuration files

`config/mongod.conf` (mounted read-only): network, TLS and keyfile settings of the three nodes. The replica-set name and
the cache size stay in `.env`. `docker compose up -d --force-recreate` applies a change.
