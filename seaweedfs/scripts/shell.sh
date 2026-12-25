#!/usr/bin/env bash
# weed shell (admin console) in the running container.
# Usage: scripts/shell.sh                              interactive
#        echo "s3.bucket.list" | scripts/shell.sh      one or more commands on stdin
set -euo pipefail
cd "$(dirname "$0")/.."
tty=()
[ -t 0 ] || tty=(-T)
exec docker compose exec ${tty[@]+"${tty[@]}"} seaweedfs seaweedfs-entrypoint shell
