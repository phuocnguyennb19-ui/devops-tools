#!/usr/bin/env bash
# Writes config/swagger-config.json: one spec per backend service, all under one API base URL.
#
#   scripts/write-config.sh [--dry-run] [https://api-host]
#
# Base URL: first argument, else $SWAGGER_API_BASE_URL, else SWAGGER_API_BASE_URL in .env.
# --dry-run prints the JSON instead of writing it. The previous file is kept as swagger-config.json.bak.
# No restart needed: the browser fetches the file on every page load.
set -euo pipefail
cd "$(dirname "$0")/.."

log() { printf 'write-config: %s\n' "$*" >&2; }
die() { log "ERROR: $*"; exit 1; }

# "Name|path under the base URL". The first entry is urls.primaryName.
SERVICES=(
  "User Service|/users/swagger/doc.json"
  "Order Service|/orders/swagger/doc.json"
)

dry_run=false
if [ "${1:-}" = "--dry-run" ]; then dry_run=true; shift; fi
[ $# -le 1 ] || die "usage: $0 [--dry-run] [https://api-host]"

base=${1:-${SWAGGER_API_BASE_URL:-}}
if [ -z "$base" ] && [ -f .env ]; then
  base=$(sed -n 's/^SWAGGER_API_BASE_URL=//p' .env | tail -n 1 | tr -d "\"'")
fi
[ -n "$base" ] || die "no base URL: pass it as an argument or set SWAGGER_API_BASE_URL in .env"
base=${base%/}
# Strict pattern: the value goes into JSON unescaped, and the UI only allows https specs.
[[ $base =~ ^https://[A-Za-z0-9.-]+(:[0-9]+)?(/[A-Za-z0-9._~/-]*)?$ ]] \
  || die "base URL must be https://host[:port][/path] without query or special characters: $base"

render() {
  local i name path sep
  printf '{\n  "urls": [\n'
  for i in "${!SERVICES[@]}"; do
    name=${SERVICES[$i]%%|*}
    path=${SERVICES[$i]#*|}
    sep=","; [ "$i" -eq $((${#SERVICES[@]} - 1)) ] && sep=""
    printf '    {\n      "name": "%s",\n      "url": "%s%s"\n    }%s\n' "$name" "$base" "$path" "$sep"
  done
  printf '  ],\n  "urls.primaryName": "%s"\n}\n' "${SERVICES[0]%%|*}"
}

if $dry_run; then
  render
  exit 0
fi

cfg=config/swagger-config.json
tmp=$(mktemp "$cfg.XXXXXX")
trap 'rm -f "$tmp"' EXIT
render >"$tmp"

if command -v python3 >/dev/null; then
  python3 -c 'import json, sys; json.load(open(sys.argv[1]))' "$tmp" || die "generated JSON is invalid"
fi

if [ -f "$cfg" ] && cmp -s "$tmp" "$cfg"; then
  log "$cfg unchanged (${#SERVICES[@]} specs, base $base)"
  exit 0
fi

note=""
if [ -f "$cfg" ]; then
  cp -p "$cfg" "$cfg.bak"
  note=" (previous: $cfg.bak)"
fi
# Mounted read-only into a container running as uid 101.
chmod 0644 "$tmp"
mv "$tmp" "$cfg"
trap - EXIT
log "$cfg written: ${#SERVICES[@]} specs, base $base$note"
