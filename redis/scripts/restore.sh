#!/usr/bin/env bash
# Restores an RDB backup (from scripts/backup.sh) into the Valkey container's /data volume.
# Downtime: Valkey is stopped for the swap and restarted. The current data is NOT deleted: dump.rdb and
# appendonlydir are moved to /data/pre-restore-<UTC timestamp>/; remove that directory by hand once the
# restored data is verified (it doubles the disk usage until then).
# With appendonly yes Valkey loads only the AOF and ignores dump.rdb (with no AOF it starts EMPTY and later
# overwrites dump.rdb), so the backup is installed as the base of a fresh multi-part AOF: appendonlydir/ with
# the RDB as base file, an empty incr file and a manifest. A copy is also kept as dump.rdb.
#
# Usage: scripts/restore.sh <backup.rdb> [--yes]
# Env:   VALKEY_CONTAINER (default: valkey), HEALTH_TIMEOUT seconds (default: 300)
set -euo pipefail

container="${VALKEY_CONTAINER:-valkey}"
health_timeout="${HEALTH_TIMEOUT:-300}"
backup="${1:-}"
assume_yes="${2:-}"

log() { printf '%s restore: %s\n' "$(date -u +%FT%TZ)" "$*" >&2; }
die() { log "ERROR: $*"; exit 1; }
sha256() { if command -v sha256sum >/dev/null; then sha256sum "$@"; else shasum -a 256 "$@"; fi; }

[ -n "$backup" ] || die "usage: $0 <backup.rdb> [--yes]"
[ -f "$backup" ] || die "$backup not found"
docker inspect "$container" >/dev/null 2>&1 || die "container $container does not exist (create it with docker compose up first)"

backup_dir=$(cd "$(dirname "$backup")" && pwd)
backup_name=$(basename "$backup")
image=$(docker inspect -f '{{.Config.Image}}' "$container")

if [ -f "$backup.sha256" ]; then
  (cd "$backup_dir" && sha256 -c "$backup_name.sha256" >/dev/null) || die "checksum mismatch for $backup"
  log "checksum OK"
else
  log "no $backup.sha256, skipping checksum"
fi
check_output=$(docker run --rm --network none --user "$(id -u):$(id -g)" -v "$backup_dir:/backup:ro" \
  --entrypoint valkey-check-rdb "$image" "/backup/$backup_name") || die "valkey-check-rdb rejected $backup"
# valkey-check-rdb exits 0 for a Redis 8 dump, but the server refuses to load it by default.
case "$check_output" in
  *"rdb-version-check relaxed"*)
    die "$backup was written by Redis, not Valkey: convert it first (README \"Migrating from the Redis stack\")" ;;
esac
expected_keys=$(printf '%s\n' "$check_output" | sed -n 's/^\[info\] \([0-9]*\) keys read$/\1/p')
[ -n "$expected_keys" ] || die "cannot read the key count from valkey-check-rdb output"
log "valkey-check-rdb OK, $expected_keys keys in backup"

if [ "$assume_yes" != "--yes" ]; then
  printf 'Replace the data of container %s with %s? Type "yes": ' "$container" "$backup_name" >&2
  read -r answer
  [ "$answer" = "yes" ] || die "aborted"
fi

ts=$(date -u +%Y%m%dT%H%M%SZ)
log "stopping $container"
docker stop -t 60 "$container" >/dev/null

# Throwaway container on the same volumes (--volumes-from), as root only to set ownership to valkey (999:1000).
docker run --rm --network none --volumes-from "$container" -v "$backup_dir:/backup:ro" \
  --user 0 --entrypoint sh "$image" -c '
    set -eu
    cd /data
    keep="pre-restore-$1"
    mkdir "$keep"
    for f in dump.rdb appendonlydir; do
      if [ -e "$f" ]; then mv "$f" "$keep/"; fi
    done
    mkdir appendonlydir
    cp "/backup/$2" appendonlydir/appendonly.aof.1.base.rdb
    : > appendonlydir/appendonly.aof.1.incr.aof
    printf "%s\n" \
      "file appendonly.aof.1.base.rdb seq 1 type b" \
      "file appendonly.aof.1.incr.aof seq 1 type i startoffset 0" > appendonlydir/appendonly.aof.manifest
    cp "/backup/$2" dump.rdb
    chown -R 999:1000 appendonlydir dump.rdb "$keep"
    chmod 700 appendonlydir "$keep"
    chmod 600 appendonlydir/* dump.rdb
  ' sh "$ts" "$backup_name"
log "previous data kept in /data/pre-restore-$ts"

log "starting $container"
docker start "$container" >/dev/null
elapsed=0
until [ "$(docker inspect -f '{{.State.Health.Status}}' "$container")" = "healthy" ]; do
  [ "$elapsed" -lt "$health_timeout" ] || die "$container not healthy after ${health_timeout}s, see: docker logs $container"
  sleep 2
  elapsed=$((elapsed + 2))
done

# Keys over all databases, from INFO keyspace ("db0:keys=N,expires=...").
actual_keys=$(docker exec "$container" sh -c \
  'VALKEYCLI_AUTH=$(cat /run/secrets/valkey_admin_password) exec valkey-cli -p "$VALKEY_PORT" --user admin --no-auth-warning INFO keyspace' \
  | tr -d '\r' | sed -n 's/^db[0-9]*:keys=\([0-9]*\),.*/\1/p' | awk '{s += $1} END {print s + 0}')
if [ "$expected_keys" -gt 0 ] && [ "$actual_keys" -eq 0 ]; then
  die "$container started EMPTY although the backup holds $expected_keys keys; previous data is in /data/pre-restore-$ts"
fi
if [ "$actual_keys" -ne "$expected_keys" ]; then
  log "WARNING: $actual_keys keys loaded, $expected_keys in backup (keys that expired since the backup are dropped)"
fi
log "OK: $container healthy, $actual_keys keys loaded (backup: $expected_keys)"
