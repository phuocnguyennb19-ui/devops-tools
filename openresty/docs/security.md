# Security

Scope: the gateway image, its config and the compose runtime. Each control cites its source file.

## Controls in place

### Image and container

| Control | Source |
|---|---|
| Base images pinned by version and digest; Alpine fixes applied at build (`apk upgrade`) | `Dockerfile` |
| Multi-stage: build tools (`-fat`, opm) stay in the builder stage | `Dockerfile` |
| Non-root `10001:10001`, no shell login, files root-owned and not writable by the app | `Dockerfile` |
| Empty build context: secrets and manifests never reach the builder | `.dockerignore` |
| Read-only root FS, `/tmp` tmpfs `noexec,nosuid`, `cap_drop: ALL`, `no-new-privileges`, pids/memory/CPU limits | `deploy/compose/compose.yml` |

### HTTP layer

| Control | Source |
|---|---|
| `server_tokens off`; headers `X-Content-Type-Options`, `X-Frame-Options`, `Referrer-Policy`, `Permissions-Policy`, HSTS set with `more_set_headers` (not lost by a location's `add_header`) | `config/nginx/nginx.conf` |
| Rate limits: 30 r/s burst 120 and 100 connections per IP (allow-listed IPs exempt), rejections logged at `warn` | `config/nginx/nginx.conf` |
| Unknown `Host` → `444`; `/nginx_status` private ranges only | `conf.d/default.conf` |
| Real client IP trusted only from Cloudflare ranges | `conf.d/ip.conf` |
| Per-site allow-lists (`$allowed_ip`, `$backend_tools_ip` for DB/admin tools) | `conf.d/ip.conf`, site files |
| CORS: explicit origin list, credentials only for those | `conf.d/kong.conf` |
| Webhook bypass matched on `$uri` only, so a query string cannot open the API | `conf.d/kong.conf` |
| Request IDs sanitized before logging/forwarding | `conf.d/security.conf` |
| `client_max_body_size 10m`; header names with `_` or invalid characters dropped | `config/nginx/nginx.conf` |
| Relative redirects (`absolute_redirect off`, `port_in_redirect off`): internal scheme/port never leak behind Cloudflare | `config/nginx/nginx.conf` |
| No `env` directive: workers see no environment variables, the gateway holds no secret | `config/nginx/nginx.conf` |

## Secrets

- `.env` and `secrets/` hold private material: git-ignored, excluded from the build context, not read by tooling.
  `.env.example` lists the key names only.
- The container gets no `env_file`: `.env` only feeds compose interpolation. `make compose-config` still uses `--quiet`.
- The gateway needs no secret: no `env` directive in `nginx.conf`.

## Known gaps

| # | Severity | Finding | Evidence | Recommendation |
|---|---|---|---|---|
| 4 | Low | HSTS is set by the origin behind Cloudflare on plain HTTP; it is effective only because Cloudflare serves HTTPS | `nginx.conf` | Keep "Always use HTTPS" on in Cloudflare |
| 5 | Info | Origin reachable directly on `8080` unless the host firewall allows only Cloudflare ranges | not verifiable from this repo | Restrict `8080` to Cloudflare IPs at the host/SG level, or use Cloudflare Tunnel |
