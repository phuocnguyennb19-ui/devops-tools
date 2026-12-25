#!/usr/bin/env bash
# First-time setup of the Swagger UI stack: .env from .env.example, and a check of config/swagger-config.json
# (valid JSON, every spec URL on https). Never overwrites an existing file. The stack has no secrets.
set -euo pipefail
cd "$(dirname "$0")/.."

log() { printf 'init: %s\n' "$*" >&2; }

if [ -e .env ]; then
  log ".env exists, kept"
  # Keys added to .env.example since this .env was created. Existing values are never changed.
  [ -z "$(tail -c1 .env)" ] || echo >> .env
  while IFS= read -r line; do
    key=${line%%=*}
    grep -q "^${key}=" .env || { printf '%s\n' "$line" >> .env; log "$key added to .env"; }
  done < <(grep -E '^[A-Za-z_][A-Za-z0-9_]*=' .env.example | grep -v '^COMPOSE_PROFILES=')
else
  (umask 077 && cp .env.example .env)
  log ".env created from .env.example"
fi

cfg=config/swagger-config.json
[ -s "$cfg" ] || { log "ERROR: $cfg missing"; exit 1; }
# Mounted read-only into a container running as uid 101.
chmod 0644 "$cfg"
if command -v python3 >/dev/null; then
  python3 - "$cfg" <<'PY' || { log "ERROR: $cfg is invalid"; exit 1; }
import json, sys
cfg = json.load(open(sys.argv[1]))
urls = cfg.get("urls") or []
assert urls, "no urls"
for u in urls:
    assert set(u) <= {"url", "name"} and u.get("name"), f"bad entry {u}"
    assert u["url"].startswith("https://"), f"not https: {u['url']}"
names = [u["name"] for u in urls]
assert cfg.get("urls.primaryName", names[0]) in names, "urls.primaryName not in urls"
print(f"init: {sys.argv[1]}: {len(urls)} specs, all https", file=sys.stderr)
PY
else
  log "python3 not found: $cfg not validated"
fi

docker network inspect devops-net >/dev/null 2>&1 \
  || log "network devops-net missing: docker network create devops-net"
log "next: docker compose build && docker compose up -d"
