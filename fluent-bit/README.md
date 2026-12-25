# fluent-bit

Ships container logs and host/container metrics to OpenSearch (`../opensearch`) and/or Elasticsearch
(`../elasticsearch`).

```
/var/lib/docker/containers/*/*-json.log (ro) --+
/proc (host CPU, memory) ----------------------+--> fluent-bit --> docker-logs-YYYY.MM.DD, docker-metrics-YYYY.MM.DD
/sys/fs/cgroup (ro, per container) ------------+
```

**Why a volume and not docker-socket-proxy:** Fluent Bit has no input that reads container logs over the Docker API. Its
`docker_events` input takes a unix socket only and returns events, not logs. In this repo the socket proxy is used by
Alloy (`../monitor`, logs to Loki); both can run together, each keeps its own copy of the logs.

## Setup

The backend must be running first.

```bash
scripts/init.sh                              # .env with this host's name; reports Docker settings that matter
docker compose build
scripts/setup-index.sh opensearch 14         # or: elasticsearch 14. Templates + retention (days); before the first up
docker compose up -d
curl -s http://127.0.0.1:2020/api/v1/health  # ok
```

`COMPOSE_PROFILES` in `.env` selects the backend: `opensearch` (default), `elasticsearch`, or `opensearch,elasticsearch`.

If `xpack.security.enabled` is turned on in `../elasticsearch`, add `docker-logs-*,docker-metrics-*` to its
`ES_APP_INDEX_PATTERNS`: Fluent Bit logs in as `app`.

## Host requirements

| Needs | Otherwise |
|---|---|
| Containers use the `json-file` log driver (devops-stacks's compose files set it) | their logs are not collected (e.g. Docker's `local` driver) |
| Docker's `systemd` cgroup driver on cgroup v2 | no per-container metrics; host CPU and memory still work |
| `DOCKER_ROOT` in `.env` = `docker info --format '{{.DockerRootDir}}'` | no logs at all |

Docker Desktop uses `cgroupfs`, so container metrics are missing there.

## Records

- Logs: `@timestamp`, `message`, `stream`, `host`, `container_id`, `container_name`, `compose_project`,
  `compose_service`. A line that is a JSON object is also stored under `json`; search it with `json.level: error`.
- Metrics: `metric` = `cpu`, `memory` or `container`, with the values in the field of the same name. `container.cpu_used`
  is a running total, not a percentage.
- To leave a container out, give it the label `fluent-bit.exclude: "true"` and recreate it.

## Delivery

Read positions and undelivered records are kept in the state volume, so restarts and backend outages lose nothing
until the buffer is full (1 GB of logs, 200 MB of metrics; then the oldest records go). A record the index rejects is
dropped and counted in `/api/v2/metrics/prometheus`. On the first start, the current log
file of every existing container is shipped from its beginning.

## Security

Fluent Bit runs as root without capabilities, on a read-only filesystem: Docker's log files belong to root. The mounted
directory also holds each container's `config.v2.json`, **environment variables included**; `config/enrich.lua` takes only
the name and labels from it. Logs are shipped as they are: a secret an application prints ends up in the index.

## Rollback

`docker compose stop` stops shipping and touches no other stack. For a version change, set the previous
`FLUENT_BIT_VERSION`, then `docker compose build && docker compose up -d`.
