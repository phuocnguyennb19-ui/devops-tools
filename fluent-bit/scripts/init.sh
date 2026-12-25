#!/usr/bin/env bash
# First-time setup: .env from .env.example with this machine's hostname. Never overwrites an existing value.
set -euo pipefail
cd "$(dirname "$0")/.."
log() { printf 'init: %s\n' "$*" >&2; }

if [ -e .env ]; then
  log ".env exists, kept"
  [ -z "$(tail -c1 .env)" ] || echo >> .env
  while IFS= read -r line; do
    key=${line%%=*}
    grep -q "^${key}=" .env || { printf '%s\n' "$line" >> .env; log "$key added to .env"; }
  done < <(grep -E '^[A-Za-z_][A-Za-z0-9_]*=' .env.example | grep -v '^COMPOSE_PROFILES=')
else
  (umask 077 && sed "s/^LOG_HOST=\$/LOG_HOST=$(hostname -s)/" .env.example > .env)
  log ".env created from .env.example"
fi

profiles=$(sed -n 's/^COMPOSE_PROFILES=//p' .env)
case ",$profiles," in *,opensearch,*)
  [ -s ../opensearch/secrets/os_fluentbit_password ] || log "missing ../opensearch/secrets: run ../opensearch/scripts/init.sh" ;;
esac
case ",$profiles," in *,elasticsearch,*)
  [ -s ../elasticsearch/secrets/es_app_password ] || log "missing ../elasticsearch/secrets: run ../elasticsearch/scripts/init.sh" ;;
esac

if info=$(docker info --format '{{.DockerRootDir}} {{.LoggingDriver}} {{.CgroupDriver}}' 2>/dev/null); then
  read -r root driver cgroup <<< "$info"
  grep -qx "DOCKER_ROOT=$root" .env || log "WARNING: Docker's data-root is $root: set DOCKER_ROOT in .env"
  [ "$driver" = json-file ] || log "default log driver is $driver: only containers that set json-file are collected"
  [ "$cgroup" = systemd ] || log "cgroup driver is $cgroup: no per-container metrics (host CPU/memory still work)"
fi
log "next: docker compose build, scripts/setup-index.sh <opensearch|elasticsearch>, docker compose up -d"
