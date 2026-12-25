#!/bin/bash
# cp-kafka turns every KAFKA_* variable into a broker property. The container gets the whole .env, so drop the
# variables that only compose and Kafka UI use before starting the broker.
set -euo pipefail

for name in $(compgen -e); do
  case "$name" in
    KAFKA_UI_* | KAFKA_CLUSTERS_* | KAFKA_HEALTH_* | KAFKA_STACK_TAG | KAFKA_CLUSTER_ID | KAFKA_BIND_IP | \
      KAFKA_1_PORT | KAFKA_INTERNAL_PORT | KAFKA_MEM_LIMIT | KAFKA_CPUS | KAFKA_PIDS_LIMIT | KAFKA_STOP_GRACE_PERIOD)
      unset "$name"
      ;;
  esac
done

# config/server.properties -> KAFKA_* (cp-kafka's naming: "." = _, "_" = __, "-" = ___). Variables already set win.
conf=${BROKER_CONFIG_FILE:-/etc/kafka-stack/server.properties}
[ -r "$conf" ] || { echo "kafka-entrypoint: $conf is missing or unreadable" >&2; exit 1; }
while IFS= read -r line || [ -n "$line" ]; do
  [[ "$line" =~ ^[[:space:]]*(#|$) ]] && continue
  [[ "$line" =~ ^([a-z0-9._-]+)=(.*)$ ]] || { echo "kafka-entrypoint: invalid line in $conf: $line" >&2; exit 1; }
  key=${BASH_REMATCH[1]} value=${BASH_REMATCH[2]}
  key=${key//_/__} key=${key//-/___} key=${key//./_}
  name="KAFKA_${key^^}"
  [ -n "${!name+x}" ] || export "$name=$value"
done < "$conf"

exec "$@"
