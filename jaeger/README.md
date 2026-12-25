# jaeger

Jaeger v2 (trace collector + UI), run with Docker Compose on the external network `devops-net`.
UI path: `/jaeger/ui`.

| Service | Image built from | Upstream (pinned by version, no digest) |
|---|---|---|
| `jaeger` | `image/jaeger.dockerfile` | `jaegertracing/jaeger:2.23.0` |

The image is tagged `${IMAGE_REGISTRY}/jaeger:${JAEGER_VERSION}`, the upstream version it is built FROM; the config
(`config/jaeger.yaml`) is baked in, so a config change is a rebuild.

## Endpoints

| From | OTLP gRPC | OTLP HTTP | Zipkin | UI / query API |
|---|---|---|---|---|
| containers on `devops-net` | `jaeger:4317` | `http://jaeger:4318` | `http://jaeger:9411/api/v2/spans` | `http://jaeger:16686/jaeger/ui/` |
| the host | `127.0.0.1:4320` | `http://127.0.0.1:4321` | not published | `http://127.0.0.1:16686/jaeger/ui/` |

Host OTLP ports are 4320/4321 because monitor-lite's Tempo publishes 4317/4318. The query API of v2 is
`<base path>/api/v3/...` (e.g. `/jaeger/ui/api/v3/services`). None of these endpoints authenticates: keep the UI
behind `../openresty` (no `conf.d` file for Jaeger exists there yet; proxy `location /jaeger/ui/` to
`http://jaeger:16686` without stripping the prefix) and never publish the OTLP ports beyond loopback.

Jaeger or Tempo: both accept OTLP, so an app picks one endpoint (or exports to both, e.g. through an OpenTelemetry
Collector).

## First-time setup

```bash
docker network create devops-net     # once per host
scripts/init.sh                        # .env from .env.example
docker compose build
docker compose up -d --wait            # healthcheck: http://127.0.0.1:13133/status inside the container
```

## Build, check, deploy

```bash
docker compose --env-file .env.example config --quiet
hadolint image/jaeger.dockerfile
shellcheck scripts/init.sh
docker tag  registry.example.com/devops/jaeger:2.23.0 registry.example.com/devops/jaeger:2.23.0-previous  # if it exists
docker compose build --pull
trivy image -q --scanners vuln --severity HIGH,CRITICAL registry.example.com/devops/jaeger:2.23.0
docker compose up -d --wait
```

Smoke test (one span over OTLP/HTTP, then the service list), from the host:

```bash
curl -fsS -H 'Content-Type: application/json' http://127.0.0.1:4321/v1/traces -d '{"resourceSpans":[{"resource":{"attributes":[{"key":"service.name","value":{"stringValue":"smoke"}}]},"scopeSpans":[{"spans":[{"traceId":"5b8efff798038103d269b633813fc60c","spanId":"eee19b7ec3c1b174","name":"op","kind":1,"startTimeUnixNano":"1700000000000000000","endTimeUnixNano":"1700000001000000000"}]}]}]}'
curl -fsS http://127.0.0.1:16686/jaeger/ui/api/v3/services     # {"services":["smoke",...]}
```

## Rollback

`JAEGER_VERSION` back to the previous version (its image is still local), or retag `<tag>-previous` to `<tag>`, then
`docker compose up -d --wait`. No data to migrate: storage is in memory.

## Sizing

Memory use grows with `JAEGER_MEMORY_MAX_TRACES` × spans per trace. 10000 traces of ~50 spans fit in the default
`JAEGER_MEMORY=1g` (`GOMEMLIMIT` 800MiB). Raise both together; past a few GB, use persistent storage
(Elasticsearch in `../elasticsearch`, or Badger on a volume) instead.

## Images and CVEs

`apk upgrade` at build time. Scan 2026-12-14 (`trivy image --severity HIGH,CRITICAL`, local build of 2.23.0): OS
packages **0** (upstream image: 6 fixable, in openssl, musl, busybox ssl_client, zlib); Jaeger binary **3 HIGH**,
left as upstream ships them:

- `GHSA-vf52-ppm4-c35w` (OpenTelemetry Collector `configgrpc` v1.69.0 / `confighttp` v0.163.0, fixed in 1.71.0):
  zstd decoder memory exhaustion before authentication on the OTLP receivers. Mitigated by reachability (OTLP only on
  `devops-net` and host loopback) and the container memory limit.
- `CVE-2026-78661` (`golang.org/x/net` v0.61.0, fixed in 0.62.0): `x/net/html` parser DoS; Jaeger does not parse
  untrusted HTML.

Fixing them means rebuilding the binary from source, which embeds the UI (a full npm build of jaeger-ui). Check
each new Jaeger release with trivy and bump `JAEGER_VERSION` once it ships the fixed modules.

## Known limits

- In-memory storage: every restart, upgrade or OOM loses all traces; one instance only.
- No authentication on the UI, query API or receivers.
- Prometheus does not scrape Jaeger (different network); health is the container healthcheck.
