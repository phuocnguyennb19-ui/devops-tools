#!/usr/bin/env bash
# Online backup: an Elasticsearch snapshot (all indices, data streams, cluster state and feature states such as
# Kibana's saved objects) into the fs repository on volume es-snapshots, then a copy of the whole repository to the
# host as backups/es-snapshots-<UTC>.tar.gz + .sha256. Elasticsearch keeps serving traffic meanwhile.
# Snapshots are incremental: the repository shares unchanged segments between snapshots, so the exported archive
# holds every snapshot still in the repository (prune them with ES_SNAPSHOT_KEEP).
#
# Usage: scripts/backup.sh [backup-dir]        (default: ./backups)
# Env:   ES_CONTAINER (default: elasticsearch)
#        ES_SNAPSHOT_KEEP  keep only the newest N snap-* snapshots in the repository (default: unset = keep all)
#        ES_SNAPSHOT_TIMEOUT seconds for the snapshot to finish (default: 1800)
set -euo pipefail

container="${ES_CONTAINER:-elasticsearch}"
backup_dir="${1:-backups}"
keep="${ES_SNAPSHOT_KEEP:-}"
timeout="${ES_SNAPSHOT_TIMEOUT:-1800}"
repo=backup
repo_path=/usr/share/elasticsearch/snapshots

log() { printf '%s backup: %s\n' "$(date -u +%FT%TZ)" "$*" >&2; }
die() { log "ERROR: $*"; exit 1; }
sha256() { if command -v sha256sum >/dev/null; then sha256sum "$@"; else shasum -a 256 "$@"; fi; }

# curl inside the container as the file-realm user admin, password from the mounted secret on curl's stdin:
# it never leaves the container or appears on a command line. Usage: es METHOD PATH [JSON-BODY]
es() {
  # shellcheck disable=SC2016  # expanded by the container's shell
  docker exec "$container" bash -c '
    printf "user = \"admin:%s\"\n" "$(</run/secrets/es_admin_password)" \
      | curl -sS -K - --fail-with-body --max-time "$4" -X "$1" -H "Content-Type: application/json" \
          "http://127.0.0.1:9200$2" ${3:+--data-binary "$3"}' es "$1" "$2" "${3:-}" "$((timeout + 60))"
}

[[ -z "$keep" || "$keep" =~ ^[1-9][0-9]*$ ]] || die "ES_SNAPSHOT_KEEP must be a positive number"
[ "$(docker inspect -f '{{.State.Health.Status}}' "$container" 2>/dev/null)" = "healthy" ] \
  || die "container $container is not running and healthy"

# Registering the repository is idempotent; it also verifies that the node can write to it.
es PUT "/_snapshot/$repo" "{\"type\":\"fs\",\"settings\":{\"location\":\"$repo_path\",\"compress\":true}}" >/dev/null \
  || die "cannot register snapshot repository $repo"

snapshot="snap-$(date -u +%Y%m%dt%H%M%Sz)"
log "snapshot $snapshot on $container"
result=$(es PUT "/_snapshot/$repo/$snapshot?wait_for_completion=true" \
  '{"indices":"*","include_global_state":true}') || die "snapshot request failed: $result"
[[ "$result" =~ \"state\":\"SUCCESS\" ]] || die "snapshot $snapshot did not succeed: $result"
[[ "$result" =~ \"failed\":0[,}] ]] || die "snapshot $snapshot has failed shards: $result"

if [ -n "$keep" ]; then
  # Names sort by time (snap-<UTC>); the snapshot just taken is the newest one. No mapfile / head -n -N: the
  # script also runs with macOS bash 3.2 and BSD head. pre-restore-* snapshots are never deleted here.
  names=$(es GET "/_cat/snapshots/$repo?h=id&s=id" | tr -d '\r' | grep '^snap-' || true)
  count=$(printf '%s\n' "$names" | grep -c '^snap-' || true)
  if [ "$count" -gt "$keep" ]; then
    for name in $(printf '%s\n' "$names" | head -n "$((count - keep))"); do
      log "deleting old snapshot $name (ES_SNAPSHOT_KEEP=$keep)"
      es DELETE "/_snapshot/$repo/$name" >/dev/null || die "cannot delete snapshot $name"
    done
  fi
fi

mkdir -p "$backup_dir"
chmod 700 "$backup_dir"
out="$backup_dir/es-snapshots-$(date -u +%Y%m%dT%H%M%SZ).tar.gz"
image=$(docker inspect -f '{{.Config.Image}}' "$container")
# Throwaway container on the same volumes as the elasticsearch user: reads the repository and streams it out as
# tar (the image has no gzip; it is compressed here), so no file ownership on the host matters. The repository is
# append-only while no snapshot runs.
docker run --rm --network none --volumes-from "$container:ro" --user 1000:0 --entrypoint tar "$image" \
  -C "$repo_path" -cf - . | gzip >"$out" || { rm -f "$out"; die "cannot export the repository"; }
chmod 600 "$out"
tar -tzf "$out" | grep -q '^\./index-[0-9]*$' || die "$out holds no repository index file"
(cd "$backup_dir" && sha256 "$(basename "$out")" >"$(basename "$out").sha256")
log "OK $snapshot, repository exported to $out ($(wc -c <"$out" | tr -d ' ') bytes)"
