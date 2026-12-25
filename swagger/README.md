# swagger-stack

Swagger UI for the backend services' OpenAPI specs, run with Docker Compose on the external network
`devops-net`. Container `swagger_ui`: `../openresty` serves it at `tools.example.com/be/document/` (allow-listed IPs only, Cloudflare TLS).

| Service | Image built from | Upstream (pinned by version, no digest) |
|---|---|---|
| `swagger_ui` | `image/swagger-ui.dockerfile` | `nginx:1.31.9-alpine3.24` + UI files from `swaggerapi/swagger-ui:v5.36.0` |

Images are tagged `${IMAGE_REGISTRY}/swagger-ui:${SWAGGER_STACK_TAG}` (publish with `docker compose push`). Upstream
versions live in the Dockerfile (`ARG SWAGGER_UI_VERSION`, `ARG NGINX_VERSION`), not in `.env`.

## Why not the upstream image

`swaggerapi/swagger-ui` runs as root and, at every start, rewrites files in `/usr/share/nginx/html` and
`/etc/nginx` (a node "configurator" + envsubst), and sends `Access-Control-Allow-Origin: *`. It cannot run
read-only or non-root, and ships node, libxml2 and sqlite only for that start-up step (21 fixable HIGH CVEs in
`v5.36.0`, 2026-12-12). This stack takes only the built UI files and serves them from the official nginx image:

- `image/swagger-initializer.js`: specs from `swagger-config.json`; `queryConfigEnabled: false` (a crafted
  `?url=` / `?configUrl=` link cannot load another spec); `validatorUrl: "none"` (spec URLs are not sent to
  validator.swagger.io).
- `image/nginx.conf`: uid 101, pid/temp in the `/tmp` tmpfs, GET/HEAD only, no source maps or build logs, no
  server version, security headers (CSP `script-src 'self'`, `frame-ancestors 'none'`, nosniff, no-referrer,
  Permissions-Policy, COOP), pre-compressed assets.

## First-time setup

```bash
docker network create devops-net     # once per host
scripts/init.sh                        # .env from .env.example + checks config/swagger-config.json
docker compose build
docker compose up -d --wait
```

## API specs: `config/swagger-config.json`

```json
{ "urls": [ { "name": "User Service", "url": "https://<api host>/swagger/doc.json" } ], "urls.primaryName": "User Service" }
```

Mounted read-only; the browser fetches it on every page load, so an edit needs no restart. `scripts/init.sh`
checks it (valid JSON, only `name`/`url`, `https://` only). Each API must answer its spec URL with a CORS header
allowing `https://tools.example.com` (the browser fetches the specs directly), and "Try it out" calls the API from the
browser the same way.

## Build, check, deploy

```bash
docker compose --env-file .env.example config --quiet        # render
hadolint image/swagger-ui.dockerfile
shellcheck scripts/init.sh
docker compose build                                          # uses SWAGGER_STACK_TAG from .env
trivy image -q --scanners vuln --severity HIGH,CRITICAL --ignore-unfixed --exit-code 1 \
  registry.example.com/devops/swagger-ui:$SWAGGER_STACK_TAG
docker compose up -d --wait
```

## Rollback

Set `SWAGGER_STACK_TAG` back to the previous tag (the old image is still local), then `docker compose up -d`. The
stack holds no data.

## Images and CVEs

Scan 2026-12-12, tag `2026.12.12-1` (`trivy image`, every severity): **0** findings (Alpine 3.24.4 after
`apk upgrade`). For comparison `swaggerapi/swagger-ui:v5.36.0`: 21 HIGH with a fix (busybox, openssl, libxml2,
nodejs, sqlite).

## Test results (local Docker Desktop, 2026-12-12, tag `2026.12.12-1`)

| Area | Result |
|---|---|
| Content: `/`, bundle, `swagger-config.json` , `/healthz`, gzip_static | pass |
| Not exposed: source maps, build logs, `nginx.conf`, `.env` → 404; POST/PUT → 403; path traversal → 400 | pass |
| Headers on 200 and 404: CSP, nosniff, X-Frame-Options, Referrer-Policy, Permissions-Policy, COOP; no version, no CORS | pass |
| Container: uid 101, no root process, read-only root and config, `cap_drop: ALL`, `no-new-privileges`, loopback port, no node | pass |
| Headless Chrome: UI renders, services in the selector, **0 CSP violations** | pass |
| Through `../openresty` (`tools.example.com/be/document/`) | non-allow-listed client → 403 before Swagger; openresty → `swagger_ui:8080` `/`, `/swagger-config.json`, `/healthz` 200 | pass |

## Known limits

- No login of its own: access control is the OpenResty IP allow-list (`$allowed_ip`). The specs themselves are
  fetched from the APIs, so whoever can open this page also needs network access to the API hosts.
- CSP `connect-src https:` lets the page call any https host (needed for specs and "Try it out" on several API
  hosts); narrow it to the API hosts once they are final.
