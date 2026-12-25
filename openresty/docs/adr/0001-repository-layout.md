# ADR 0001: Repository layout by concern

Date: 2026-12-08 · Status: accepted, `deploy/kubernetes/` part superseded by [ADR 0002](0002-compose-only.md)

## Context

The gateway had config (`nginx/`, `lua/`), the compose runtime (`compose.yml`) and every Kubernetes artifact
(`k8s/`: helmfile, values templates, namespace manifests, admission policy, PrometheusRules, ConfigMaps) side by side
at the top level, plus an empty `data/` and no README. Sibling projects (`../devsecops`, `../k8s-monitoring`)
reference the Kubernetes files by path.

## Decision

- `config/`: what the gateway loads at runtime (compose bind mounts).
- `deploy/compose/`: the compose runtime. `name: openresty` pins the project name so the container, network
  attachment and the `openresty_openresty-cache` volume keep their names.
- `deploy/kubernetes/`: one Helmfile release. Inside it, `values/` (chart values and value generators), `manifests/`
  (objects the presync hook applies), `monitoring/` (PrometheusRules), `configmap/` and `network-policy.yaml` at the
  release root (same place as in `../k8s-monitoring`, which `../devsecops/scripts/network-map-test.sh` relies on).
- `docs/` for architecture, runbook, security, observability and ADRs. A root `Makefile` for local tasks; the
  delivery pipeline stays in `../devsecops`.

## Consequences

- Helmfile `readFile`/`readDirEntries` in `values/*.gotmpl` resolve relative to `values/`, so they read
  `../configmap` and `../network-policy.yaml`. The chart path gained one `../`.
- Compose paths are relative to `deploy/compose/`; run it through the Makefile (`--env-file .env`) or with `-f`.
- `../devsecops` (Makefile `GATEWAY_K8S`, `drill.sh`, generators, docs) and `../k8s-monitoring` comments were
  updated in the same change. The generated `slo.yaml` and `slo-sla.json` changed only in their path text.
- Verified on 2026-12-08: offline render byte-identical to the previous layout; `make -C ../devsecops gate` green;
  full `make deploy` flow on `kind-devsecops` (openresty revision 4, no pod restart) and `verify.sh` all checks
  passed; compose up/health/down on a scratch network.
