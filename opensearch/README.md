# opensearch

Single-node OpenSearch 3 and OpenSearch Dashboards (optional, profile `dashboards`). Stores the container logs and
metrics shipped by `../fluent-bit`. It can run next to `../elasticsearch`: container names and host ports differ.

| Service | Image built from | Host port (loopback) | On `devops-net` |
|---|---|---|---|
| `opensearch` | `opensearchproject/opensearch:3.10.1` | `9201` | `https://opensearch:9200` |
| `opensearch-dashboards` | `opensearchproject/opensearch-dashboards:3.10.0` | `5602` | `http://opensearch-dashboards:5601` |

Dashboards had no 3.10.1 image on 2026-12-23; it must share OpenSearch's major.minor.

## Setup

```bash
docker network create devops-net       # if it does not exist yet
scripts/init.sh                          # .env, passwords, CA + node certificate (never overwrites)
docker compose build
docker compose up -d --wait
../fluent-bit/scripts/setup-index.sh opensearch 14    # index templates + retention in days
```

Linux: OpenSearch needs `vm.max_map_count` >= 262144:
`echo 'vm.max_map_count = 262144' | sudo tee /etc/sysctl.d/90-opensearch.conf && sudo sysctl --system`

Open `http://127.0.0.1:5602`, log in as `admin` (password: `secrets/os_admin_password`), then create the index
patterns `docker-logs-*` and `docker-metrics-*` with time field `@timestamp`.

## Users and secrets

| User | Secret file | Rights |
|---|---|---|
| `admin` | `os_admin_password` | everything |
| `kibanaserver` | `os_dashboards_password` | Dashboards' own connection |
| `fluentbit` | `os_fluentbit_password` | append to `docker-logs-*` and `docker-metrics-*`; no read, no delete |

Also in `secrets/`: `os_dashboards_cookie_key`, `ca.crt`, `node.crt`, `node.key` and `ca.key` (signs new
certificates, mounted nowhere: keep a copy off this host).

### Rotating a password

The files are loaded into the security index on the **first start only**. Afterwards change the password in OpenSearch
first (Dashboards > Security > Internal users, as `admin`), then write the same value to the secret file and restart the
containers that read it: `opensearch` for `admin`, Dashboards for `kibanaserver`, Fluent Bit for `fluentbit`.

### Renewing the node certificate

`node.crt` expires after 825 days (`openssl x509 -in secrets/node.crt -noout -enddate`). Move `ca.crt`, `ca.key`,
`node.crt` and `node.key` away, run `scripts/init.sh`, then recreate OpenSearch, Dashboards and Fluent Bit: the CA
changes too.

## Limits

- One node, no replicas and no snapshot script: losing the `opensearch-data` volume loses the logs.
- Dashboards serves plain HTTP. Publish it only behind a TLS reverse proxy and set `DASHBOARDS_COOKIE_SECURE=true`.

## Rollback

Set the previous versions in `.env`, `docker compose build`, `docker compose up -d --wait`. A data directory written by a
newer OpenSearch version may not open in an older one. `docker compose down` keeps the data; `down -v` deletes it.
