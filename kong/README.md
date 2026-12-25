# Kong Gateway

Kong Gateway **OSS 3.9.5** with **PostgreSQL**, run by Docker Compose. Hardened for production:
non-root, read-only containers, no open host ports, Admin API on localhost only, images with no fixable CVEs.

```
Internet → Cloudflare → OpenResty (../openresty) → Kong (kong_cp:8000) → your services
                                                      │
                                                      └─ shared PostgreSQL (../postgres, postgres:5432 on devops-net)
```

Kong publishes only loopback ports on the host (Security below). OpenResty reaches it over the shared Docker network
`devops-net` (all stacks), and every backend service must join that network too.

## Quick start

```bash
docker network create devops-net    # once per host (skip if another stack already created it)
make secrets                          # checks ../postgres/secrets/kong_pg_password (see ../postgres)
make build                            # build the 3 images
make up                               # start: database → migrations → Kong
make sync                             # load the global plugins from config/kong.yaml
make consumer NAME=my-app             # create an API key for a client (printed once)
```

`config/kong.yaml` ships with one example service: replace it with yours as shown in [Add a service and a route](#add-a-service-and-a-route),
then test it from any container on `devops-net`:

```bash
docker run --rm --network devops-net curlimages/curl:8.23.0 -s -i -H "apikey: <key>" http://kong_cp:8000/orders
```

## Commands

Run `make` to see this list.

| Command | What it does |
|---|---|
| `make secrets` | Check the database password exists (created by `../postgres/scripts/provision.sh secrets`) |
| `make check` | Offline checks: Dockerfiles, `config/kong.yaml`, custom plugins, `compose.yml` |
| `make build` | Build the images (kong, postgres, deck) |
| `make scan` | Fail if any image has a CVE with a fix available |
| `make scan-all` | List every CVE, including ones with no fix yet |
| `make up` | Start or update the stack (runs migrations first) |
| `make down` | Stop the stack (the database is kept) |
| `make ps` / `make logs` | Container status / follow Kong logs |
| `make diff` | Preview what `sync` would change in Kong |
| `make sync` | Apply `config/kong.yaml` to Kong |
| `make consumer NAME=<name>` | Create an API client and print its key once |
| `make backup` | Dump the database to `backups/` |
| `make migrate` | After a Kong upgrade: run the database migrations |

## Files

| Path | What it is |
|---|---|
| `config/kong.yaml` | **The gateway config**: services, routes, plugins. Edit this, then `make diff` and `make sync` |
| `example/kong.yaml` | Example services to copy into `config/kong.yaml` (key-auth, route-level rate limit, disabled plugin). Never synced |
| `env/kong.env` | Kong settings (listeners, `KONG_PLUGINS`, logging, security). Committed and packed by `../tools/make-setup.sh`, like the two below: never put a secret in them |
| `env/kong-migrations.env`, `env/deck.env` | Settings of the other containers |
| `.env` (optional, from `env/.env.example`) | Image versions and CPU/memory limits |
| `plugins/` | Your own Lua plugins (see [plugins/README.md](plugins/README.md)) |
| `../postgres/secrets/kong_pg_password` | Database password, owned by the shared PostgreSQL stack (`provision.sh`), never committed |
| `Dockerfile`, `image/` | Image builds for Kong, PostgreSQL and decK |
| `compose.yml` | The containers: `kong-migrations`, `kong` (`kong_cp`), `deck`. The database is the shared `../postgres` |

`config/kong.yaml` is applied with **decK**. decK only manages what is in that file: `make sync` creates, updates
**and deletes** Kong objects so that Kong matches the file. Consumers created with `make consumer` are not in the
file and are left alone.

## Add a service and a route

A **service** is your backend. A **route** is the path (and methods, hosts...) that sends requests to it.

1. Make sure the backend container joins the `devops-net` network, for example in its compose file:

   ```yaml
   services:
     orders-api:
       networks: [devops-net]
   networks:
     devops-net:
       external: true
   ```

2. Add it under `services:` in `config/kong.yaml` (more complete blocks to copy: [example/kong.yaml](example/kong.yaml)):

   ```yaml
   services:
     - name: orders-api
       url: http://orders-api:8080        # container name and port; for https:// also add tls_verify: true
       connect_timeout: 5000              # ms
       read_timeout: 60000
       write_timeout: 60000
       retries: 2
       routes:
         - name: orders
           paths:
             - /orders                    # https://<api-host>/orders/... goes to this service
           protocols: [http]              # OpenResty terminates TLS and calls Kong over http
           methods: [GET, POST]           # other methods get 404
       plugins:
         - name: key-auth                 # require an API key (header "apikey")
           config:
             key_names: [apikey]
             key_in_header: true
             key_in_query: false          # keys in URLs end up in logs
             key_in_body: false
             hide_credentials: true       # do not forward the key to the backend
   ```

   Keys are not written in this file: create them with `make consumer NAME=<name>` (see [API clients](#api-clients-consumers)).

   `strip_path` is `true` by default: `/orders/42` reaches the backend as `/42`. Set `strip_path: false` to keep
   the `/orders` prefix.

3. Preview and apply:

   ```bash
   make diff    # shows: creating service orders-api, creating route orders, ...
   make sync
   ```

To remove a service or route, delete its block from the file and run `make diff` and `make sync`.

## Add a plugin

Kong ships many plugins (rate-limiting, cors, ip-restriction, jwt, acl, request-transformer, ...; see the
[plugin hub](https://docs.konghq.com/hub/)). They are already installed: you only add them to `config/kong.yaml`.

Where you put the plugin decides what it applies to:

```yaml
plugins:                      # 1. top level: every request (global)
  - name: correlation-id

services:
  - name: orders-api
    plugins:                  # 2. under a service: every route of that service
      - name: key-auth
    routes:
      - name: orders
        plugins:              # 3. under a route: only that route
          - name: rate-limiting
            config:
              minute: 100
              limit_by: ip
              policy: local
```

The most specific one wins: a plugin on a route **replaces** the global plugin with the same name for that route
(in the example above, `/orders` gets 100 per minute instead of the global 50 per second and 1200 per minute).

Then run `make diff` and `make sync`. No restart is needed.

Plugins enabled globally today: `correlation-id` (X-Request-ID), `request-size-limiting` (10 MB),
`rate-limiting` (50/s and 1200/min per IP), `response-transformer` (security headers), `prometheus` (metrics on
`kong_cp:8100/metrics`).

**Your own plugin (Lua):** put it in `plugins/<name>/`, add the name to `KONG_PLUGINS`, rebuild. Step by step in
[plugins/README.md](plugins/README.md).

## Disable or remove a plugin

**Turn it off but keep its config:** add `enabled: false`, then `make diff` and `make sync`.

```yaml
plugins:
  - name: response-transformer
    enabled: false
    config:
      ...
```

**Remove it:** delete the plugin block from `config/kong.yaml`, then `make diff` and `make sync`.

**Remove your own (custom) plugin from Kong completely**, in this order:

1. Delete it from `config/kong.yaml` and run `make sync`.
2. Remove its name from `KONG_PLUGINS` in `env/kong.env` and `env/kong-migrations.env`.
3. `make up`.

Keep this order: if the database still holds config for a plugin that is no longer in `KONG_PLUGINS`, Kong
refuses to start with `<name> plugin is in use but not enabled`.

## API clients (consumers)

```bash
make consumer NAME=mobile-app     # prints the key once: store it in your secret manager
```

The client sends the key in the `apikey` header. Keys are never written in `config/kong.yaml`.

## Security

- **Admin API:** only on `127.0.0.1:8100` inside the Kong container. No network can reach it; decK reaches it by
  sharing the Kong container's network. The Kong Manager GUI is off.
- **Loopback host ports only:** the proxy (`:8000`) and the read-only status and metrics (`:8100`) are reachable
  from `devops-net` and, for local testing, on the host at `127.0.0.1:${KONG_LOCAL_PORT:-8000}` and
  `127.0.0.1:${KONG_STATUS_LOCAL_PORT:-8100}`.
- **Database:** the shared PostgreSQL of ../postgres on `devops-net`, the same network as OpenResty and the other
  stacks, so isolation rests on its role passwords (Docker secret, SCRAM-SHA-256) and `pg_hba`, not on the network.
- **Containers:** non-root, read-only filesystem, all Linux capabilities dropped, `no-new-privileges`, CPU, memory,
  PID and open-file limits.
- **Kong:** no `Server`/`Via`/`X-Kong-*` headers, user-supplied Lua code disabled (`KONG_UNTRUSTED_LUA=off`), no
  usage reports, client IP taken from `X-Forwarded-For` only when the request comes from a private address.

### Resource limits

Defaults, change them in `.env` (see `env/.env.example`). Swap is off. Keep `KONG_NGINX_WORKER_PROCESSES`
(in `env/kong.env`) at or below `KONG_CPUS`.

| Container | Memory limit | CPUs | Used when idle (measured) |
|---|---|---|---|
| `kong_cp` | 1 GB | 2.0 | 154 MiB |
| `kong-migrations` | 512 MB | 1.0 | runs once |
| `deck` | 256 MB | 0.5 | runs on demand |

## Backup, upgrade and rollback

- **Backup:** `make backup` writes `backups/kong-<date>.dump`. It contains API keys in clear text (Kong OSS stores
  them unhashed): encrypt it and keep it off the host.
- **Restore** into an empty database: `pg_restore -U kong -d kong --no-owner < backups/<file>.dump`.
- **Upgrade Kong:** `make backup`, set `KONG_VERSION` in `.env`, `make build scan`, `make migrate`, `make up`.
  (`make up` alone does not upgrade the database schema: Kong then stops with
  `New migrations available; run 'kong migrations up'`.)
- **Roll back a config change:** revert `config/kong.yaml` in git, then `make sync`.
- **Roll back the Kong version:** set the previous `KONG_VERSION` and `make up`. If the upgrade already ran
  migrations, restore the backup taken before it.

## Tested (2026-12-09, Docker Desktop)

| Check | Result |
|---|---|
| `make check` | pass |
| CVEs (trivy) | 0 fixable in all 3 images; Kong has 0 HIGH/CRITICAL (64 MEDIUM + 6 LOW wait for an Ubuntu fix) |
| Network | Admin API not reachable from any network (result from the original stack, which had its own database on a private network) |
| API key | missing, wrong or in the query string → 401; valid → 200 |
| Limits | 11 MB body → 413; request 51 within a second → 429 with `Retry-After` |
| Config | add service + route, route-level plugin, `enabled: false`, removal: all applied by `make sync` as described |
| Operations | restart keeps config; `make up` can be re-run; no password in logs; backup restores correctly |

## Known limits

- Rate limiting is per Kong node and approximate under a burst of parallel requests. For several Kong nodes or a
  strict limit, switch the plugin to `policy: redis`.
- Database traffic is not encrypted (it stays on the private Docker network).
- Re-run `make build scan` regularly to pick up new Ubuntu and Alpine security fixes.

## Own database

`scripts/init.sh --own-db` runs kong with its own PostgreSQL (`compose.db.yml`, container `kong-db`) instead of `../postgres`.
Moving existing data and rollback: `../README.md`, "One database per tool".
