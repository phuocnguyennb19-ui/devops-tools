#!/bin/sh
# Commands of the peerdb-temporal image (run behind file-env, so POSTGRES_PWD is already set).
#   server     temporal-server with all services in one process (frontend, history, matching, worker)
#   schema     create or upgrade the temporal and temporal_visibility schemas; safe to rerun
#   namespace  create the PeerDB namespace and its MirrorName search attribute; safe to rerun
set -eu

server() {
  # Listen on every interface (the healthcheck uses 127.0.0.1) and advertise the container IP
  # for membership between the services.
  BIND_ON_IP=0.0.0.0
  TEMPORAL_BROADCAST_ADDRESS=${TEMPORAL_BROADCAST_ADDRESS:-$(getent hosts "$(hostname)" | awk '{print $1; exit}')}
  # Named TEMPORAL_* in .env because every PeerDB service reads the same file.
  LOG_LEVEL=${TEMPORAL_LOG_LEVEL:-warn}
  NUM_HISTORY_SHARDS=${TEMPORAL_HISTORY_SHARDS:-4}
  export BIND_ON_IP TEMPORAL_BROADCAST_ADDRESS LOG_LEVEL NUM_HISTORY_SHARDS
  exec temporal-server start
}

schema() {
  SQL_PASSWORD=$POSTGRES_PWD
  export SQL_PASSWORD
  for db in temporal temporal_visibility; do
    dir=temporal
    [ "$db" = temporal_visibility ] && dir=visibility
    echo "schema: ${db}"
    # setup-schema -v 0.0 only creates the schema_version tables when they are missing;
    # update-schema then applies every versioned step newer than the recorded version.
    temporal-sql-tool --plugin postgres12 --ep "$POSTGRES_SEEDS" -p "${DB_PORT:-5432}" \
      -u "$POSTGRES_USER" --db "$db" setup-schema -v 0.0
    temporal-sql-tool --plugin postgres12 --ep "$POSTGRES_SEEDS" -p "${DB_PORT:-5432}" \
      -u "$POSTGRES_USER" --db "$db" update-schema -d "/etc/temporal/schema/postgresql/v12/${dir}/versioned"
  done
}

namespace() {
  ns=${PEERDB_TEMPORAL_NAMESPACE:?}
  if ! temporal operator namespace describe --namespace "$ns" >/dev/null 2>&1; then
    temporal operator namespace create --namespace "$ns" --retention "${TEMPORAL_NAMESPACE_RETENTION:-72h}"
  fi
  # A new namespace takes a few seconds to reach every service: retry, but not forever.
  tries=0
  until temporal operator search-attribute list --namespace "$ns" 2>/dev/null | grep -qw MirrorName; do
    tries=$((tries + 1))
    if [ "$tries" -gt 60 ]; then
      echo "namespace: MirrorName search attribute still missing in ${ns} after 60 attempts" >&2
      exit 1
    fi
    temporal operator search-attribute create --namespace "$ns" --name MirrorName --type Text >/dev/null 2>&1 || true
    sleep 2
  done
  echo "namespace ${ns} ready with search attribute MirrorName"
}

case "${1:-}" in
  server | schema | namespace) "$1" ;;
  *)
    echo "usage: temporal-run server|schema|namespace" >&2
    exit 2
    ;;
esac
