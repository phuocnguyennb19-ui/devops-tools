# Operations runbook

Environment classes follow the global policy: local/dev writes are routine; staging/UAT and prod need explicit
approval, a shown diff and a rollback path.

## Health

| Signal | Where |
|---|---|
| Liveness/readiness | `GET /healthz` → `200 Nginx Working` (default server, no backend dependency) |
| Container health | compose `healthcheck` and Dockerfile `HEALTHCHECK` (wget `/healthz`, 30s) |
| Connections | `/nginx_status` (127.0.0.1 and private ranges only) |

## Docker Compose

### Deploy

```bash
make build && make test && make compose-config
make up
make ps                      # STATUS shows (healthy)
curl -fsS http://127.0.0.1:${OPENRESTY_PORT:-8080}/healthz
```

### Config change (no downtime)

1. Copy the file aside (this directory has no git history): `cp config/nginx/conf.d/x.conf /tmp/x.conf.bak`.
2. Edit, then `make test`.
3. `make reload` (runs `openresty -t` in the container first, then `-s reload`; old workers drain).
4. Check `make logs` for `[emerg]`/`[error]` and probe the changed host.

Rollback: restore the copy, `make reload`.

### Image upgrade

Change `OPENRESTY_VERSION`, `BUILDER_DIGEST` and `RUNTIME_DIGEST` together in the `Dockerfile`
(`docker buildx imagetools inspect openresty/openresty:<tag>`), bump the image tag in `compose.yml`
and `IMAGE` in the `Makefile`, then `make build test`. Rollback: `docker compose ... up -d` with the previous tag.

## Add a site

1. `config/nginx/conf.d/<name>.conf`: `listen 8080;`, `server_name`, an access check
   (`if ($allowed_ip = 0) { return 403; }`), locations with `set $backend <svc>:<port>; proxy_pass http://$backend;`
   and `include snippets/proxy-headers.conf;`.
2. Shared `map`s go into a shared file, never duplicated across sites.
3. `make test`, then `make reload`.

## Troubleshooting

| Symptom | Likely cause | Check |
|---|---|---|
| `502` on one host | backend down or name not resolvable from the gateway | `docker compose ... exec openresty wget -qO- http://<svc>:<port>/`; backend on `devops-net`? |
| `403` | client IP not in `$allowed_ip` / `$backend_tools_ip`, or real IP not restored | access log `remote_addr`; `ip.conf` |
| `503` / `429` bursts | `limit_req`/`limit_conn` per IP | access log status, `nginx.conf` zones |
| Edit to `nginx.conf` ignored | single-file bind mount kept the old inode | recreate the container |
| `permission denied` on a mounted file | not readable by UID 10001 | `ls -l config/...` |
