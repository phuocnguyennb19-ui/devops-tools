#!/usr/bin/env bash
# First-time setup: create the files compose.yml expects, from compose.yml itself.
#   - .env from .env.example (if .env does not exist)
#   - every file listed under the top-level `secrets:` of compose.yml, with a random value
#     (openssl rand -base64 32: the charset and >=16 length the entrypoint requires)
# Existing files are never overwritten and secret values are never printed. Existing secrets are checked
# against the entrypoint rules (charset, length) so a bad file fails here instead of at container start.
#
# Usage: scripts/init.sh [--dry-run]
set -euo pipefail

cd "$(dirname "$0")/.."

dry_run=false
case "${1:-}" in
  "") ;;
  --dry-run) dry_run=true ;;
  *) echo "usage: $0 [--dry-run]" >&2; exit 2 ;;
esac

log() { printf 'init: %s\n' "$*" >&2; }
die() { log "ERROR: $*"; exit 1; }
run() { if $dry_run; then log "(dry-run) $*"; else "$@"; fi; }

for bin in docker openssl; do
  command -v "$bin" >/dev/null || die "$bin is required"
done

if [ -e .env ]; then
  log ".env exists, kept"
  if ! $dry_run; then
    # Keys added to .env.example since this .env was created. Existing values are never changed.
    [ -z "$(tail -c1 .env)" ] || echo >> .env
    while IFS= read -r line; do
      key=${line%%=*}
      grep -q "^${key}=" .env || { printf '%s\n' "$line" >> .env; log "$key added to .env"; }
    done < <(grep -E '^[A-Za-z_][A-Za-z0-9_]*=' .env.example | grep -v '^COMPOSE_PROFILES=')
  fi
else
  [ -f .env.example ] || die ".env.example not found"
  run cp .env.example .env
  run chmod 600 .env
  log ".env created from .env.example: review IMAGE_TAG, VALKEY_MAXMEMORY, VALKEY_MEM_LIMIT, VALKEY_CPUS"
fi

# Paths under the top-level `secrets:` key of compose.yml, read directly so that --dry-run works without .env.
secret_files=$(awk '/^secrets:/ {s=1; next} /^[^ ]/ {s=0} s && $1 == "file:" {print $2}' compose.yml)
[ -n "$secret_files" ] || die "no file-based secrets found in compose.yml"

check_secret() {
  local f=$1 value
  value=$(cat "$f")
  case "$value" in
    *[!A-Za-z0-9_.+/=-]*) die "$f must contain only [A-Za-z0-9_.+/=-]" ;;
  esac
  [ "${#value}" -ge 16 ] || die "$f must be at least 16 characters"
}

while IFS= read -r file; do
  dir=$(dirname "$file")
  if [ ! -d "$dir" ]; then
    run mkdir -p "$dir"
  fi
  run chmod 700 "$dir"

  name=${file#./}
  if [ -s "$file" ]; then
    check_secret "$file"
    log "$name exists, kept"
  else
    if $dry_run; then
      log "(dry-run) $name would be created"
    else
      (umask 077 && openssl rand -base64 32 | tr -d '\n' > "$file")
      log "$name created"
    fi
  fi
  # Containers run as uid 999 / 1000 and must read the file; the 0700 directory keeps other host users out.
  run chmod 0444 "$file"
done <<< "$secret_files"

# The entrypoint refuses to start if the three ACL passwords are equal.
if ! $dry_run; then
  pw_hashes=$(for f in valkey_password valkey_admin_password valkey_insight_password; do
    [ -s "secrets/$f" ] && openssl dgst -sha256 -r "secrets/$f" | cut -d' ' -f1
  done)
  [ "$(sort <<< "$pw_hashes" | uniq -d)" = "" ] || die "the ACL passwords in secrets/ must all differ"
fi

if ! docker network inspect devops-net >/dev/null 2>&1; then
  log "network devops-net does not exist: docker network create devops-net"
fi
log "done"
