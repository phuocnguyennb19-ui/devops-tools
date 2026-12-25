# Architecture

Sources: `config/nginx/`, `deploy/compose/compose.yml`, `Dockerfile`. Facts below cite the
file they come from.

## Request path

```mermaid
flowchart LR
  client([Client]) -->|HTTPS| cf[Cloudflare<br/>TLS, WAF]
  cf -->|HTTP :8080<br/>CF-Connecting-IP| gw[OpenResty gateway]
  gw -->|default server| deny[444 unknown Host<br/>/healthz, /nginx_status]
  gw -->|Host routing<br/>set $backend + proxy_pass| be[Backends<br/>Kong, FE, BO, CMS, Keycloak,<br/>Grafana, DB admin tools...]
  gw -->|/&lt;name&gt;-grpc/ h2c| grpc[gRPC services]
```

1. Cloudflare terminates TLS; the gateway only listens on plain HTTP `8080` (`nginx.conf`, `default.conf`).
2. `ip.conf` restores the client address from `CF-Connecting-IP` for Cloudflare ranges (`set_real_ip_from`) and
   defines the allow-lists `$allowed_ip`, `$backend_tools_ip`, `$internal_net`.
3. The `server_name` picks the site file in `conf.d/`. Unknown hosts hit the `default_server` and get `444`.
4. Each location resolves its backend per request: `set $backend <svc>:<port>; proxy_pass http://$backend;`, with
   `resolver` set in `nginx.conf`. The gateway starts and passes `openresty -t` even when a backend is down.
5. Global controls on every request: security headers (`more_set_headers`), `limit_req` 30 r/s burst 120 and
   `limit_conn` 100 per IP (allow-listed IPs exempt through `$limit_key`), JSON access log to stdout.

## Components

| Path | Role |
|---|---|
| `config/nginx/nginx.conf` | `http` block: workers, logs, headers, rate limits, temp paths under `/tmp`, `lua_package_path`, `include conf.d/*.conf` |
| `config/nginx/conf.d/default.conf` | default server, `/healthz` (container health), `/nginx_status` (private ranges), `http2 on` (h2c for gRPC) |
| `config/nginx/conf.d/security.conf` | `$req_id` (sanitized X-Request-ID), `$connection_upgrade` |
| `config/nginx/conf.d/ip.conf` | Cloudflare real IP, access allow-lists |
| `config/nginx/conf.d/maps-nextjs.conf` | device/cache maps shared by the Next.js front office |
| `config/nginx/conf.d/<site>.conf` | one virtual host each (`kong`, `nextjs`, `keycloak`, `grafana`, `kafka`, `mongo`, `postgres`, `redis`, `tools`) |
| `config/nginx/snippets/` | `proxy-headers.conf` (required in every proxy location), `proxy-long`, `proxy-stream`, `nextjs-*-cache`, `grpc-common`, `no-cache` |

`map`/`geo` variables share one `http` context across all `conf.d/` files, so each can be defined only once.

## Runtime

| | Docker Compose |
|---|---|
| Definition | `deploy/compose/compose.yml` |
| Config source | `config/` bind mounts (read-only) |
| Config change | `make reload` (no restart) |
| Replicas | 1 |
| Resolver | Docker DNS `127.0.0.11` |
| Network | external network `devops-net` (shared by every devops-stacks stack) |
| Metrics | `stub_status` (`/nginx_status`) |
| Ingress | host port `${OPENRESTY_PORT:-8080}` |
