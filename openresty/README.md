# OpenResty Gateway

Reverse proxy for the dev/integration (UAT) environments. Cloudflare terminates TLS and forwards plain HTTP to this
gateway, which routes by `Host` to backend services. It runs as one hardened container (Docker Compose).

| | |
|---|---|
| Runtime | OpenResty `1.31.9.1-1` (nginx + LuaJIT), Alpine, pinned by version and digest (`Dockerfile`) |
| Listens on | `8080/tcp` plain HTTP |
| Image | `${IMAGE_REGISTRY}/openresty-gateway:1.0.0` (`registry.example.com/devops`) for Docker Compose; nothing from the build context is copied in |
| Config | mounted at runtime, never baked into the image |
| Environments | Docker Compose on a host |

## Repository layout

```
openresty/
├── Dockerfile                  image: OpenResty + opm Lua libs, non-root, read-only friendly
├── Makefile                    build, test, compose runtime (make help)
├── .env.example                variables compose needs; copy to .env (git-ignored)
├── config/                     runtime config for Docker Compose (bind-mounted read-only)
│   ├── nginx/
│   │   ├── nginx.conf          http block: headers, rate limits, JSON logs, resolver
│   │   ├── conf.d/             one file per site + shared maps (ip.conf, security.conf, maps-nextjs.conf)
│   │   └── snippets/           per-location includes (proxy headers, long/stream proxy, Next.js cache, gRPC)
│   └── lua/                    utils.lua
├── deploy/
│   └── compose/compose.yml     single-container runtime (project name pinned to "openresty")
├── docs/                       architecture, operations runbook, security, observability, ADRs
└── secrets/                    private material (git-ignored, never read by tooling)
```

Why this layout: [docs/adr/0001-repository-layout.md](docs/adr/0001-repository-layout.md).

## Quick start (Docker Compose)

Prerequisites: Docker with Compose v2, an external network `devops-net` (shared by every devops-stacks stack) that the backends also join.

```bash
cp .env.example .env            # optional overrides (UID, port, limits)
docker network create devops-net    # once per host, if it does not exist
make build                      # image registry.example.com/devops/openresty-gateway:1.0.0
make test                       # openresty -t + luajit -bl against config/
make compose-config             # validates compose without printing env values
make up                         # starts the gateway (touches the real gateway: run deliberately)
curl -fsS http://127.0.0.1:8080/healthz
```

Config change without restart: edit `config/`, then `make reload` (runs `openresty -t` first).
`nginx.conf` is a single-file bind mount: an editor that saves by replacing the file leaves the container on the old
inode, so recreate the container (`make down up`) after editing it.

## Validate

| Check | Command | Covers |
|---|---|---|
| nginx + Lua syntax (compose config) | `make test` | `config/` |
| Compose file | `make compose-config` | `deploy/compose/compose.yml` |

## Documentation

- [Architecture](docs/architecture.md): request path, components, runtime
- [Operations runbook](docs/operations.md): deploy, reload, rollback, adding a site, troubleshooting
- [Security](docs/security.md): controls in place, secrets handling, known gaps
- [Observability](docs/observability.md): logs, metrics
- [ADRs](docs/adr/)
