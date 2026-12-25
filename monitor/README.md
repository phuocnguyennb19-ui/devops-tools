# Monitor lite: metrics, logs, traces for a single Linux VM

The `../monitor` stack without Fluent Bit: container stdout/stderr reaches Loki through Alloy only (no receiver for
logs that apps push). Alerts are evaluated by Prometheus and sent to Telegram by Alertmanager. Project `monitor-lite`, images `monitor-lite/<svc>`, networks
`monitor-lite` and `monitor-lite-docker-api`, fixed container names (= service names): do not run it on the same
host as `../monitor`.

Docker Compose stack that runs next to the OpenResty gateway (`../Openresty`). Every image is built from
`image/<svc>.dockerfile` (core) or `exporters/image/<svc>.dockerfile` (exporter), and the config in
`config/` is baked into the image, so every config change is a new `MONITOR_TAG` and rollback is going
back to the old tag.

```
compose.yml              core: prometheus, alertmanager, grafana, loki, alloy, tempo
image/                   core Dockerfiles
config/                  config baked into the core images
exporters/compose.yml    node-exporter, cadvisor, nginx/postgres/kafka exporter, docker-socket-proxy
exporters/image/         exporter Dockerfiles
exporters/db/            one exporter per own database of a tool (<tool>-db), off by default
scripts/deploy.sh        check → build → up → status / rollback
```

`compose.yml` pulls `exporters/compose.yml` into the same `monitor-lite` project with `include:`, so it is still one
`.env` and one `up -d` command. To add an exporter: a service in `exporters/compose.yml`, a Dockerfile in
`exporters/image/`, a scrape job in `config/prometheus/prometheus.yml`.

```
apps (devops-net) ──OTLP 4317/4318──▶ tempo ◀── grafana ──▶ prometheus ──▶ alertmanager ──▶ Telegram
                                         └── span metrics, service graph (remote write) ──▶ prometheus
docker logs ──▶ socket-proxy ──▶ alloy ──▶ loki ◀──┘
                                                    │ scrape
                                                                  ├─ node-exporter (host PID + rootfs, node-exporter:9100)
                                                                  ├─ cadvisor ──▶ socket-proxy (per-container metrics)
                                                                  ├─ nginx-exporter ──▶ openresty:8080/nginx_status
                                                                  ├─ postgres-exporter ──▶ $PG_HOST
                                                                  ├─ kafka-exporter ──▶ $KAFKA_BOOTSTRAP
                                                                  └─ prometheus, alertmanager, grafana, loki, alloy, tempo
Cloudflare ──▶ OpenResty (conf.d/grafana.conf) ──▶ grafana:3000
```

| Service | Upstream image (pinned version) | Data | Access |
|---|---|---|---|
| prometheus | ghcr.io/prometheus/prometheus v3.16.0 (rebuilt from source) | `prometheus-data`, 15d / 40GB | `127.0.0.1:9090` |
| alertmanager | ghcr.io/prometheus/alertmanager v0.35.1 (rebuilt from source) | `alertmanager-data` (silences) | `127.0.0.1:9093` |
| grafana | grafana/grafana 13.3.3 (server rebuilt from source) | `grafana-data` (SQLite) | via OpenResty |
| loki | grafana/loki 3.7.11 (rebuilt from source) | `loki-data`, 31 days | internal |
| alloy | grafana/alloy v1.23.0 (rebuilt from source) | `alloy-data` (log read positions) | internal |
| tempo | grafana/tempo 3.1.2 (rebuilt from source), monolithic, no Kafka needed | `tempo-data`, 7 days | via Grafana; OTLP `tempo:4317`/`tempo:4318` on `devops-net` |
| node-exporter | ghcr.io/prometheus/node-exporter v1.13.1 (rebuilt from source) | – | internal (`node-exporter:9100`) |
| cadvisor | ghcr.io/google/cadvisor v0.61.1 (rebuilt from source) | – | internal |
| nginx / postgres / kafka exporter | 1.5.4 / v0.21.1 / v1.12.0 (all rebuilt from source) | – | internal |
| docker-socket-proxy | tecnativa/docker-socket-proxy v0.5.0 | – | only network `monitor-lite-docker-api` |

Prometheus and Alertmanager bind to loopback only: use an SSH tunnel
(`ssh -L 9090:127.0.0.1:9090 -L 9093:127.0.0.1:9093 <vm>`).

## Setup (once on the VM)

1. The shared network exists (`docker network create devops-net`) and OpenResty, PostgreSQL and Kafka run on it
   (defaults `openresty:8080`, `postgres:5432`, `kafka-1:29092`), or change `NGINX_STATUS_URI` / `PG_HOST` /
   `KAFKA_BOOTSTRAP` to a reachable address.
2. `cp .env.example .env` then edit: `MONITOR_TAG`, `MONITOR_HOST`, `GRAFANA_ROOT_URL`, `TELEGRAM_CHAT_ID`, targets.
3. Postgres: the exporter scrapes the shared PostgreSQL of `../postgres` over `devops-net`. Its role
   (`postgres_exporter`, `pg_monitor`) and password file `../postgres/secrets/postgres_exporter_password`
   (mode 0444) come from `../postgres/scripts/provision.sh secrets` and `apply`: nothing to create here.
   Tools with their own PostgreSQL (`scripts/init.sh --own-db` in their folder) each get an exporter here. Start the
   tool first, then:
   ```bash
   scripts/init.sh --own-db keycloak kong      # adds exporters/db/<tool>.yml to COMPOSE_FILE in .env
   ```
   They share the job `postgres`, with `instance` = `<tool>-db` (`postgres` = the shared server): same alerts, and a
   server filter in the Datastores dashboard. To stop scraping one, remove its file from `COMPOSE_FILE`, then
   `scripts/deploy.sh up`.
4. Secrets. Compose file secrets are bind mounts that keep the host's owner/mode, so they must be chowned
   to the UID running in the container:
   ```bash
   umask 077
   openssl rand -base64 24 > secrets/grafana_admin_password
   openssl rand -base64 32 > secrets/grafana_secret_key      # DO NOT change after the first run
   read -rs token && printf '%s' "$token" > secrets/alertmanager_telegram_token; unset token   # from @BotFather
   sudo chown 472:0 secrets/grafana_admin_password secrets/grafana_secret_key
   sudo chown 65534:65534 secrets/alertmanager_telegram_token
   sudo chmod 0400 secrets/*
   ```
   The Grafana admin password only applies when the DB is first created; change it in the UI afterwards.
5. OpenResty: `conf.d/grafana.conf` currently uses `server_name grafana.example.com`; change it to the real domain
   and match it with `GRAFANA_ROOT_URL`.

## Deploy

Run on the VM, from the repo directory. `scripts/deploy.sh` wraps the procedure below and stops at the first
failing step:

```bash
# 0. bump MONITOR_TAG in .env (e.g. 2026.12.05-1); never rebuild over the running tag
scripts/deploy.sh check      # 1. preflight: compose >= 2.20, .env renders, secrets exist + correct
                             #    owner/0400, devops-net,
                             #    containerd socket, >= 20G free
scripts/deploy.sh build      # 2. build --pull, validate config in the image (promtool, loki,
                             #    alloy), promtool test rules, CVE gate (trivy)
scripts/deploy.sh up         # 3. write the running tag to .deploy-history, up -d --wait, smoke test:
                             #    every Prometheus target up
scripts/deploy.sh status     # container + target status
```

If `up` reports a health or smoke test failure: `scripts/deploy.sh rollback`.

Manual checks after deploy:
- `127.0.0.1:9090/alerts` loads and shows the rule groups.
- Telegram works end to end (sends one test alert, resolved after 5 minutes):
  `docker exec alertmanager amtool alert add TestAlert severity=warning --annotation=summary=test --alertmanager.url=http://127.0.0.1:9093`
- Grafana > Explore > Loki: `{service="openresty"}` has logs.
- `python3 tools/check_dashboards.py --prom http://127.0.0.1:9090 --loki <loki>` reports no ERROR.

## Rollback

Old image tags are kept on the machine (do not `docker image prune -a` while the previous tag is still the rollback version).

```bash
scripts/deploy.sh rollback   # MONITOR_TAG ← previous tag in .deploy-history, up -d --wait, smoke test
```

Volumes are not touched on rollback. Exception: upgrading an upstream version may migrate data (Grafana
DB, Loki/Tempo blocks) that the old version cannot read; back up the volumes before upgrading an upstream version.

## Operations

- Change config: edit files in `config/`, bump `MONITOR_TAG`, then build → validate → `up -d`.
- Alert rules: `config/prometheus/rules/*.yml`, evaluated by Prometheus, routed in
  `config/alertmanager/alertmanager.yml`. `Watchdog` always fires and is dropped: point its route at an external dead
  man's switch, otherwise nothing tells you when the whole stack is dead.
- Resource alerts follow the USE method (`node.yml`, `containers.yml`): disk (fill trend 24h/4h, nearly full,
  inode, read-only, I/O saturation), memory (available, PSI, swap, OOM), CPU (utilisation, PSI
  saturation, steal), fd, conntrack, network errors, clock; container restart/OOM/memory vs
  limit/throttling. `critical` = act now, `warning` = during working hours; the critical tier
  inhibits the warning one. Every alert has `summary`, `description` (with the value), `runbook` (`docs/runbooks.md`)
  and `dashboard`. When changing a threshold, also update `tests/prometheus/resources_test.yml`.
- Container metrics (cAdvisor): `container_*` with label `name` (container name),
  `container_label_com_docker_compose_service`, `..._project`. Rules in `rules/containers.yml`:
  continuous restarts, OOM kill, RAM > 90% of limit, CPU throttling. Only containers with `mem_limit`/`cpus`
  get limit/throttling alerts.
- Logs of every container on the host go to Loki with labels `container`, `service`, `compose_project`,
  `stream`, `host`; OpenResty additionally has `status_class` (`2`..`5`). Use `| json` for the other fields when querying.
- Traces: apps send OTLP to `tempo:4317` (gRPC) or `tempo:4318` (HTTP) on the `devops-net` network, setting
  `service.name`. View them in Grafana > Explore > Tempo (TraceQL, service map). Tempo generates RED metrics
  (`traces_spanmetrics_*`) and the service graph (`traces_service_graph_*`) itself and remote-writes them to Prometheus.
  Links: a log with `"trace_id"` → trace; trace → log (Loki) and metrics; exemplar points on a latency
  chart → trace.
  Why not Jaeger: Jaeger >= 2.21 dropped the HTTP API v1 that Grafana 13's Jaeger datasource needs
  (verified: `/api/services` returns 404 on 2.23.0), and 2.20.0 has 25 HIGH CVEs.

## Dashboards (Grafana, folder "Monitor")

Generated from code: edit `tools/gen_dashboards.py`, run `python3 tools/gen_dashboards.py`, rebuild the grafana
image. Do not hand-edit the JSON files in `config/grafana/dashboards/` (they are overwritten). Dashboards are provisioned
read-only; they link to each other through the "Monitor dashboards" menu.

| Dashboard | Use for |
|---|---|
| SRE Overview | Start here. Gateway SLO (30-day availability, remaining error budget, 1h/6h burn rate, SLO choice 99.9/99.5/99%), gateway golden signals, platform health (targets down, firing alerts, host, containers), RED per service from traces |
| Gateway (OpenResty) | Per vhost: requests, 5xx, p95, upstream status, top error/slow URIs, connections, 5xx log lines |
| Services (traces) | RED per service and endpoint, exemplar → trace, service map, calls between services |
| Host | CPU, load, memory, PSI, disk, network, OOM, clock skew |
| Containers | CPU, memory (vs limit), throttling, network, disk, restarts, OOM per container |
| Logs | Log volume and error-looking lines per service, regex log search, filter by service / container |
| Datastores | PostgreSQL (connections, TPS, cache hit, deadlocks, size), Kafka (brokers, under-replicated partitions, consumer lag, messages/s) |
| Monitoring stack | Health of the stack itself: scrape targets, Prometheus, Loki, Alloy, Tempo |

The gateway SLI comes from OpenResty's JSON access log in Loki: request = stdout line of service
`openresty`, error = `status_class="5"` (label set by Alloy), latency = `request_time`. The log field `host`
(vhost) is extracted as `vhost` because it clashes with Loki's `host` label.

Check every dashboard query against a running Prometheus/Loki:
`python3 tools/check_dashboards.py --prom http://127.0.0.1:9090 --loki http://<loki>:3100`
(OK = has data, EMPTY = valid but no series yet, ERROR = server rejected the query).
- Kafka with SASL/TLS: kafka-exporter only accepts the password via flag, not configured here.

## Images and CVEs

Upstream images are pinned by version (no digest). Every Dockerfile:
- Alpine base images (grafana, cadvisor, docker-socket-proxy): `apk upgrade --no-cache` at build
  to get the latest OS patches. So two builds with the same `MONITOR_TAG` may differ in OS packages: always build a
  new tag instead of rebuilding over an old one.
- All except docker-socket-proxy: rebuild the binary from source with Go 1.27.5 and patched dependencies, then copy
  it over the upstream image. Drop the build stage when upstream ships a patched release.

Scan after every build (blocks the deploy if there is a new CVE with a fix):

```bash
for s in prometheus grafana loki alloy tempo node-exporter nginx-exporter \
         postgres-exporter kafka-exporter docker-socket-proxy cadvisor; do
  trivy image -q --scanners vuln --severity HIGH,CRITICAL --ignore-unfixed monitor-lite/$s:$TAG
done
```

Scan result 2026-12-17 (local arm64 build, trivy 0.74.0), HIGH/CRITICAL:

| Image | Remaining | Why not fixed |
|---|---|---|
| prometheus, alertmanager, loki, alloy, tempo, node-exporter, postgres-exporter, kafka-exporter, nginx-exporter | 0 | – |
| docker-socket-proxy, cadvisor | 0 on amd64 (OS packages checked); 1 HIGH on arm64: busybox CVE-2026-38754 | Alpine has not published the fixed busybox for aarch64 yet; `apk upgrade` picks it up |
| grafana 13.3.3 | 6 HIGH in the loki, prometheus and tempo datasource plugins: Go 1.27.3, `x/net` (CVE-2026-97044/97047/97048/97049/97050/97053), plus the same busybox CVE on arm64 | The plugins are signed, and a rebuilt binary is refused as "modified signature". The newest catalog versions (loki 13.2.6, prometheus 13.3.2, tempo 13.5.1) have the same CVEs |

Until the plugins are fixed, the CVE gate in `scripts/deploy.sh build` fails on grafana.

## Known limits

- One VM, one replica: no HA. Loki/Tempo store on local disk; to scale, move both to
  object storage (S3/MinIO); Tempo microservices mode needs Kafka as well.
- cAdvisor mounts the containerd socket (required to get container names, verified in the lab): this socket is
  equivalent to root on the host, same as the upstream deploy (`/var/run:/var/run:ro`).
- No automatic volume backup yet.

## Configuration files

Grafana: `config/grafana/grafana.ini`, baked into the image. A `GF_<SECTION>_<KEY>` variable in `.env` wins over it. Bump
`MONITOR_TAG` and rebuild after a change.
