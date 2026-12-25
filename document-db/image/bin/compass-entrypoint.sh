#!/bin/sh
# Compass Web reads its settings only from CW_* variables. Build the ones that carry secrets from the mounted
# files here, so they live only in this process's environment and never in `docker inspect`.
# UI login: OIDC (Keycloak) when COMPASS_OIDC_ISSUER is set, otherwise HTTP basic auth.
set -eu

die() { echo "compass-entrypoint: $*" >&2; exit 1; }

read_secret() { # read_secret <name>: non-empty [A-Za-z0-9] only (used verbatim in a URI)
  value=$(cat "/run/secrets/$1")
  case "$value" in
    "" | *[!A-Za-z0-9]*) die "/run/secrets/$1 must be non-empty [A-Za-z0-9]" ;;
  esac
  printf '%s' "$value"
}

: "${DOCUMENTDB_REPLSET:?}"
CW_MONGO_URI="mongodb://compass:$(read_secret documentdb_compass_password)@documentdb-primary:27017,documentdb-secondary:27017/?replicaSet=${DOCUMENTDB_REPLSET}&authSource=admin&tls=true&tlsCAFile=/run/secrets/documentdb_tls_ca"
export CW_MONGO_URI

if [ -n "${COMPASS_OIDC_ISSUER:-}" ]; then
  : "${COMPASS_OIDC_CLIENT_ID:?set COMPASS_OIDC_CLIENT_ID with COMPASS_OIDC_ISSUER}"
  [ -s /run/secrets/compass_oidc_client_secret ] || die "secrets/compass_oidc_client_secret is empty (Keycloak client secret)"
  CW_OIDC_ISSUER=$COMPASS_OIDC_ISSUER
  CW_OIDC_CLIENT_ID=$COMPASS_OIDC_CLIENT_ID
  CW_OIDC_CLIENT_SECRET=$(tr -d '\n' < /run/secrets/compass_oidc_client_secret)
  CW_SESSION_SECRET=$(read_secret compass_session_secret)
  export CW_OIDC_ISSUER CW_OIDC_CLIENT_ID CW_OIDC_CLIENT_SECRET CW_SESSION_SECRET
  [ -z "${COMPASS_OIDC_REDIRECT_URI:-}" ] || export CW_OIDC_REDIRECT_URI="$COMPASS_OIDC_REDIRECT_URI"
  [ -z "${COMPASS_OIDC_ALLOWED_GROUPS:-}" ] || export CW_OIDC_ALLOWED_GROUPS="$COMPASS_OIDC_ALLOWED_GROUPS"
  unset CW_BASIC_AUTH_USERNAME
else
  : "${CW_BASIC_AUTH_USERNAME:?}"
  CW_BASIC_AUTH_PASSWORD=$(read_secret compass_basic_auth_password)
  export CW_BASIC_AUTH_PASSWORD
fi

exec docker-entrypoint.sh "$@"
