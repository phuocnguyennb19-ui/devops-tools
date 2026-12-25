#!/usr/bin/env bash
# Restores a snapshot taken by scripts/backup.sh.
#
#   scripts/restore.sh <snapshot>|latest [--yes]
#       Full restore of one snapshot from the repository on volume es-snapshots: every non-dot index and data
#       stream, the cluster state (templates, ILM policies, persistent settings) and every feature state (Kibana
#       saved objects, native users/roles...). Kibana is stopped meanwhile.
#       The current data is NOT lost: a snapshot pre-restore-<UTC> of the whole cluster is taken first, and only
#       after it succeeded are the indices / data streams that the snapshot will restore deleted (by explicit name).
#       Indices created after the snapshot are left as they are. Delete pre-restore-* by hand once the restored
#       data is verified (README "Backup / restore").
#
#   scripts/restore.sh --import <es-snapshots-<UTC>.tar.gz> [--yes]
#       Loads an archive exported by backup.sh into an EMPTY repository volume (new host, lost volume), then lists
#       its snapshots; restore one of them with the first form. Refuses a repository that already has content.
#
# Env: ES_CONTAINER (default: elasticsearch), KIBANA_CONTAINER (default: kibana),
#      ES_RESTORE_TIMEOUT seconds (default: 1800)
set -euo pipefail

container="${ES_CONTAINER:-elasticsearch}"
kibana="${KIBANA_CONTAINER:-kibana}"
timeout="${ES_RESTORE_TIMEOUT:-1800}"
repo=backup
repo_path=/usr/share/elasticsearch/snapshots

log() { printf '%s restore: %s\n' "$(date -u +%FT%TZ)" "$*" >&2; }
die() { log "ERROR: $*"; exit 1; }
sha256() { if command -v sha256sum >/dev/null; then sha256sum "$@"; else shasum -a 256 "$@"; fi; }

# Same helper as backup.sh: curl in the container as admin, password from the secret on curl's stdin.
es() {
  # shellcheck disable=SC2016  # expanded by the container's shell
  docker exec "$container" bash -c '
    printf "user = \"admin:%s\"\n" "$(</run/secrets/es_admin_password)" \
      | curl -sS -K - --fail-with-body --max-time "$4" -X "$1" -H "Content-Type: application/json" \
          "http://127.0.0.1:9200$2" ${3:+--data-binary "$3"}' es "$1" "$2" "${3:-}" "$((timeout + 60))"
}
# The strings of the only array in a filter_path response ({"snapshots":[{"indices":["a","b"]}]} -> a, b), one per
# line. Index and data stream names never contain quotes.
json_strings() { sed -n 's/.*\[\([^][]*\)\].*/\1/p' | tr ',' '\n' | tr -d '" ' | grep . || true; }
confirm() {
  [ "$assume_yes" = "--yes" ] && return
  printf '%s Type "yes": ' "$1" >&2
  read -r answer
  [ "$answer" = "yes" ] || die "aborted"
}
register_repo() {
  es PUT "/_snapshot/$repo" "{\"type\":\"fs\",\"settings\":{\"location\":\"$repo_path\",\"compress\":true}}" >/dev/null \
    || die "cannot register snapshot repository $repo"
}

[ $# -ge 1 ] || die "usage: $0 <snapshot>|latest [--yes]  |  $0 --import <archive.tar.gz> [--yes]"
[ "$(docker inspect -f '{{.State.Health.Status}}' "$container" 2>/dev/null)" = "healthy" ] \
  || die "container $container is not running and healthy"
image=$(docker inspect -f '{{.Config.Image}}' "$container")

if [ "$1" = "--import" ]; then
  archive="${2:-}"
  assume_yes="${3:-}"
  [ -f "$archive" ] || die "archive $archive not found"
  if [ -f "$archive.sha256" ]; then
    (cd "$(dirname "$archive")" && sha256 -c "$(basename "$archive").sha256" >/dev/null) || die "checksum mismatch for $archive"
    log "checksum OK"
  else
    log "no $archive.sha256, skipping checksum"
  fi
  tar -tzf "$archive" | grep -q '^\./index-[0-9]*$' || die "$archive is not a snapshot repository export"
  content=$(docker run --rm --network none --volumes-from "$container:ro" --user 1000:0 --entrypoint ls "$image" -A "$repo_path")
  [ -z "$content" ] || die "repository volume is not empty; --import only fills an empty one"
  confirm "Import $archive into the empty repository of $container?"
  gzip -dc "$archive" | docker run -i --rm --network none --volumes-from "$container" --user 1000:0 \
    --entrypoint tar "$image" -xf - -C "$repo_path" || die "cannot extract $archive"
  # Re-register so Elasticsearch rereads the repository (DELETE only unregisters, it removes no file).
  es DELETE "/_snapshot/$repo" >/dev/null 2>&1 || true
  register_repo
  log "imported; snapshots now in the repository:"
  es GET "/_cat/snapshots/$repo?v&h=id,status,start_time,indices&s=id"
  exit 0
fi

snapshot="$1"
assume_yes="${2:-}"
register_repo
if [ "$snapshot" = "latest" ]; then
  snapshot=$(es GET "/_cat/snapshots/$repo?h=id,status&s=id" | tr -d '\r' | awk '$1 ~ /^snap-/ && $2 == "SUCCESS" {n = $1} END {print n}')
  [ -n "$snapshot" ] || die "no successful snap-* snapshot in repository $repo"
fi
[[ "$snapshot" =~ ^[a-z0-9._-]+$ ]] || die "invalid snapshot name $snapshot"
state=$(es GET "/_snapshot/$repo/$snapshot?filter_path=snapshots.state") || die "snapshot $snapshot not found: $state"
[[ "$state" =~ \"state\":\"SUCCESS\" ]] || die "snapshot $snapshot is not in state SUCCESS"

# What the restore brings back and what of it exists now. Dot-prefixed indices and data streams are system / feature
# data (Kibana, security...): the restored feature states replace them, so they are never deleted here.
snap_streams=$(es GET "/_snapshot/$repo/$snapshot?filter_path=snapshots.data_streams" | json_strings | grep -v '^\.' || true)
snap_indices=$(es GET "/_snapshot/$repo/$snapshot?filter_path=snapshots.indices" | json_strings | grep -v '^\.' || true)
live_streams=$(es GET "/_data_stream?expand_wildcards=all&filter_path=data_streams.name" | grep -o '"name":"[^"]*"' | cut -d'"' -f4 | grep -v '^\.' || true)
live_indices=$(es GET "/_cat/indices?h=index&expand_wildcards=all" | tr -d '\r ' | grep -v '^\.' || true)
del_streams=$(comm -12 <(printf '%s\n' "$snap_streams" | sort -u) <(printf '%s\n' "$live_streams" | sort -u) | grep . || true)
del_indices=$(comm -12 <(printf '%s\n' "$snap_indices" | sort -u) <(printf '%s\n' "$live_indices" | sort -u) | grep . || true)

log "snapshot $snapshot: $(printf '%s\n' "$snap_indices" | grep -c . || true) indices, $(printf '%s\n' "$snap_streams" | grep -c . || true) data streams, plus cluster state and feature states"
log "to be replaced: indices [$(printf '%s' "$del_indices" | tr '\n' ' ')] data streams [$(printf '%s' "$del_streams" | tr '\n' ' ')]"
confirm "Replace the data of $container with snapshot $snapshot (a pre-restore snapshot is taken first)?"

# Kibana is started again however the script ends (success, error or Ctrl-C).
if [ "$(docker inspect -f '{{.State.Running}}' "$kibana" 2>/dev/null)" = "true" ]; then
  log "stopping $kibana (it writes to its own indices)"
  docker stop -t 60 "$kibana" >/dev/null
  trap 'log "starting $kibana"; docker start "$kibana" >/dev/null' EXIT
fi

pre="pre-restore-$(date -u +%Y%m%dt%H%M%Sz)"
log "safety snapshot $pre"
result=$(es PUT "/_snapshot/$repo/$pre?wait_for_completion=true" '{"indices":"*","include_global_state":true}') \
  || die "safety snapshot failed, nothing was changed: $result"
[[ "$result" =~ \"state\":\"SUCCESS\" && "$result" =~ \"failed\":0[,}] ]] \
  || die "safety snapshot $pre did not fully succeed, nothing was changed: $result"

for name in $del_streams; do
  log "deleting data stream $name"
  es DELETE "/_data_stream/$name" >/dev/null || die "cannot delete data stream $name (current data is in $pre)"
done
if [ -n "$del_indices" ]; then
  log "deleting indices $(printf '%s' "$del_indices" | tr '\n' ',')"
  es DELETE "/$(printf '%s' "$del_indices" | tr '\n' ',')" >/dev/null || die "cannot delete indices (current data is in $pre)"
fi

log "restoring $snapshot"
result=$(es POST "/_snapshot/$repo/$snapshot/_restore?wait_for_completion=true" \
  '{"indices":"*,-.*","include_global_state":true}') || die "restore failed (current data is in $pre): $result"
[[ "$result" =~ \"failed\":0[,}] ]] || die "restore has failed shards (current data is in $pre): $result"

es GET "/_cluster/health?wait_for_status=yellow&timeout=${timeout}s" >/dev/null || die "cluster not yellow/green after restore"
log "OK: $snapshot restored; previous state kept as snapshot $pre"
es GET "/_cat/indices?v&h=health,status,index,docs.count&s=index" >&2
