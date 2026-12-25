# Observability

## Logs

JSON access log to stdout (`log_format main escape=json`, `config/nginx/nginx.conf`), error log to stderr.
Compose rotates with `json-file` (10 MB × 5, `deploy/compose/compose.yml`).

## Metrics

`/nginx_status` on 8080: raw `stub_status` (connections, requests total), private ranges only. The `nginx-exporter`
in `../monitor/exporters/compose.yml` is the Prometheus side. There are no per-request (status, latency) metrics.
