#!/usr/bin/env bash
# clickhouse-client as admin inside the container. The password is read there, never on a command line.
# Usage: scripts/client.sh                       interactive
#        scripts/client.sh --query "SELECT 1"    any clickhouse-client option
#        scripts/client.sh < file.sql
set -euo pipefail
flags=(-i)
if [ -t 0 ] && [ -t 1 ]; then flags+=(-t); fi
# shellcheck disable=SC2016 # expanded inside the container
exec docker exec "${flags[@]}" clickhouse bash -c \
  'CLICKHOUSE_USER=admin CLICKHOUSE_PASSWORD="$(</run/secrets/ch_admin_password)" HOME=/tmp exec clickhouse-client "$@"' bash "$@"
