#!/bin/bash
# Healthy = the node answers over TLS as admin and the cluster is green or yellow.
# The password goes to curl on stdin (-K -), never on a command line.
set -euo pipefail
pw=$(</run/secrets/os_admin_password)
health=$(printf 'user = "admin:%s"\n' "$pw" \
  | curl -sSf -K - --max-time 4 --cacert /run/secrets/os_ca_crt 'https://localhost:9200/_cluster/health?local=true')
[[ "$health" =~ \"status\":\"(green|yellow)\" ]]
