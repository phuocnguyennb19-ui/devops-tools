#!/usr/bin/env bash
# Online backup of the Valkey dataset: BGSAVE, wait for it to finish, copy dump.rdb out of the container,
# check it with valkey-check-rdb and write a .sha256 next to it. Valkey keeps serving traffic meanwhile.
#
# Usage: scripts/backup.sh [backup-dir]        (default: ./backups)
# Env:   VALKEY_CONTAINER (default: valkey), BGSAVE_TIMEOUT seconds (default: 600)
set -euo pipefail

container="${VALKEY_CONTAINER:-valkey}"
backup_dir="${1:-backups}"
timeout="${BGSAVE_TIMEOUT:-600}"

log() { printf '%s backup: %s\n' "$(date -u +%FT%TZ)" "$*" >&2; }
die() { log "ERROR: $*"; exit 1; }

# valkey-cli inside the container as the ACL user admin (BGSAVE and INFO are admin commands), authenticated
# from the mounted secret: the password never leaves the container.
rcli() {
  docker exec "$container" sh -c \
    'VALKEYCLI_AUTH=$(cat /run/secrets/valkey_admin_password) exec valkey-cli -p "$VALKEY_PORT" --user admin --no-auth-warning "$@"' sh "$@"
}
persistence_field() { rcli INFO persistence | tr -d '\r' | sed -n "s/^$1://p"; }
sha256() { if command -v sha256sum >/dev/null; then sha256sum "$@"; else shasum -a 256 "$@"; fi; }

[ "$(docker inspect -f '{{.State.Running}}' "$container" 2>/dev/null)" = "true" ] \
  || die "container $container is not running"

saves_before=$(persistence_field rdb_saves)
log "BGSAVE on $container (rdb_saves=$saves_before)"
# SCHEDULE: if an AOF rewrite is running, the save starts right after it instead of failing.
rcli BGSAVE SCHEDULE >/dev/null

elapsed=0
until [ "$(persistence_field rdb_saves)" -gt "$saves_before" ] \
      && [ "$(persistence_field rdb_bgsave_in_progress)" = "0" ]; do
  [ "$elapsed" -lt "$timeout" ] || die "BGSAVE did not finish within ${timeout}s"
  sleep 1
  elapsed=$((elapsed + 1))
done
[ "$(persistence_field rdb_last_bgsave_status)" = "ok" ] || die "BGSAVE failed, see: docker logs $container"

mkdir -p "$backup_dir"
chmod 700 "$backup_dir"
out="$backup_dir/valkey-$(date -u +%Y%m%dT%H%M%SZ).rdb"
docker cp "$container:/data/dump.rdb" "$out"
chmod 600 "$out"

image=$(docker inspect -f '{{.Config.Image}}' "$container")
abs_dir=$(cd "$backup_dir" && pwd)
docker run --rm --network none --user "$(id -u):$(id -g)" -v "$abs_dir:/backup:ro" \
  --entrypoint valkey-check-rdb "$image" "/backup/$(basename "$out")" >/dev/null \
  || die "valkey-check-rdb rejected $out"

(cd "$backup_dir" && sha256 "$(basename "$out")" > "$(basename "$out").sha256")
log "OK $out ($(wc -c < "$out" | tr -d ' ') bytes, valkey-check-rdb passed)"
