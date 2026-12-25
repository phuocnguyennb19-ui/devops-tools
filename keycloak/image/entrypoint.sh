#!/bin/bash
# Reads the passwords from the secret files into the variables Keycloak reads, then runs kc.sh. Keycloak has no
# *_FILE variables of its own; this way compose and `docker inspect` show no password.
#   /run/secrets/keycloak_db_password     required  -> KC_DB_PASSWORD
#   /run/secrets/keycloak_admin_password  optional  -> KC_BOOTSTRAP_ADMIN_PASSWORD (only used while the master
#                                                      realm has no admin user, i.e. on the first start)
set -euo pipefail

read_secret() { # read_secret <variable> <file> <required|optional>
  local var=$1 file=$2 value
  if [ ! -r "$file" ]; then
    [ "$3" = optional ] && return 0
    echo "entrypoint: $file is not readable" >&2
    exit 1
  fi
  value=$(<"$file")
  if [ -z "$value" ]; then
    echo "entrypoint: $file is empty" >&2
    exit 1
  fi
  export "$var=$value"
}

read_secret KC_DB_PASSWORD /run/secrets/keycloak_db_password required
read_secret KC_BOOTSTRAP_ADMIN_PASSWORD /run/secrets/keycloak_admin_password optional

exec /opt/keycloak/bin/kc.sh "$@"
