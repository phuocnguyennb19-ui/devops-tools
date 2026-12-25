#!/bin/bash
# Healthy = the node answers as the admin user (independent of the app role) and the cluster is green or yellow.
# Yellow is expected on a single node when an index asks for replicas. Red (a primary shard unassigned, e.g. while
# the data is still being recovered after a start) keeps the container unhealthy.
# The password goes to curl on stdin (-K -): it never appears on a command line.
set -euo pipefail

pw=$(<"${ES_ADMIN_PASSWORD_FILE:-/run/secrets/es_admin_password}")
health=$(printf 'user = "admin:%s"\n' "$pw" \
  | curl -sSf -K - --max-time 4 'http://127.0.0.1:9200/_cluster/health?local=true')
[[ "$health" =~ \"status\":\"(green|yellow)\" ]]
