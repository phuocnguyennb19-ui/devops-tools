#!/bin/sh
# Entrypoint shim shared by the PeerDB and Temporal images.
# For every <NAME>_FILE variable, export <NAME> with the file's content and remove <NAME>_FILE,
# then exec the command. Secrets stay in /run/secrets files: compose and `docker inspect` only
# show the path. PeerDB and Temporal read these values only from the environment.
# Every service gets the same .env but mounts only its own secrets: a <NAME>_FILE that is not mounted
# is reported and dropped.
set -eu

for name in $(env | sed -n 's/^\([A-Za-z_][A-Za-z0-9_]*\)_FILE=.*/\1/p'); do
  eval "file=\${${name}_FILE}"
  # shellcheck disable=SC2154  # assigned by the eval above
  if [ ! -e "$file" ]; then
    echo "file-env: ${name}_FILE=${file} not mounted in this service, ignored" >&2
    unset "${name}_FILE"
    continue
  fi
  if [ ! -r "$file" ]; then
    echo "file-env: ${name}_FILE=${file} is not readable" >&2
    exit 1
  fi
  if eval "[ -n \"\${${name}:-}\" ]"; then
    echo "file-env: both ${name} and ${name}_FILE are set" >&2
    exit 1
  fi
  value=$(cat "$file")
  export "${name}=${value}"
  unset "${name}_FILE"
done
unset name file value

# Go soft memory limit of the two workers, kept below their mem_limit so the GC works harder instead of OOM-killing.
case "${2:-}" in
  worker) export GOMEMLIMIT="${FLOW_WORKER_GOMEMLIMIT:-1800MiB}" ;;
  snapshot-worker) export GOMEMLIMIT="${FLOW_SNAPSHOT_GOMEMLIMIT:-900MiB}" ;;
esac

exec "$@"
