#!/bin/sh
# Reads the RedisInsight encryption key and the Valkey password from Docker secrets and exports them only to
# the node process, so they are not part of the container config shown by `docker inspect`.
set -eu

read_secret() {
  if [ ! -s "$1" ] || [ ! -r "$1" ]; then
    echo "redisinsight-entrypoint: secret $1 is missing, empty or unreadable by uid $(id -u)" >&2
    exit 1
  fi
  cat "$1"
}

# Encrypts the connection passwords RedisInsight stores in /data. Without it they are stored in plain text.
RI_ENCRYPTION_KEY=$(read_secret "${RI_ENCRYPTION_KEY_FILE:-/run/secrets/redisinsight_encryption_key}")
export RI_ENCRYPTION_KEY

# Pre-configured connection to the stack's Valkey as the least-privilege ACL user "redisinsight"
# (RI_REDIS_HOST/PORT/USERNAME/ALIAS come from compose).
if [ -n "${RI_REDIS_HOST:-}" ]; then
  RI_REDIS_PASSWORD=$(read_secret "${RI_REDIS_PASSWORD_FILE:-/run/secrets/valkey_insight_password}")
  export RI_REDIS_PASSWORD
fi

exec "$@"
