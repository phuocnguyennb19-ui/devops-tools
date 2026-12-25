#!/bin/bash
# Builds the runtime config on a tmpfs (certificates + users with bcrypt hashes), then starts OpenSearch.
# Users: admin (operators, healthcheck), kibanaserver (Dashboards' own connection), fluentbit (append-only).
set -euo pipefail

home=/usr/share/opensearch
conf=/run/opensearch/config

fail() { echo "opensearch-entrypoint: $*" >&2; exit 1; }

heap="${OPENSEARCH_HEAP_SIZE:?OPENSEARCH_HEAP_SIZE is required}"
[[ "$heap" =~ ^[1-9][0-9]*[mg]$ ]] || fail "OPENSEARCH_HEAP_SIZE must look like 512m or 2g"

umask 077
rm -rf "$conf"
mkdir -p "$conf/certs"
cp -R "$home/config/." "$conf/"
for f in ca.crt node.crt node.key; do
  src="/run/secrets/os_${f/./_}"
  [ -s "$src" ] && [ -r "$src" ] || fail "secret $src is missing, empty or unreadable by uid $(id -u)"
  cp "$src" "$conf/certs/$f"
  chmod 0600 "$conf/certs/$f"
done

users="$conf/opensearch-security/internal_users.yml"
rm -f "$users"
printf '_meta:\n  type: "internalusers"\n  config_version: 2\n' >"$users"
add_user() { # add_user <user> <secret file>
  local pw hash
  [ -s "$2" ] && [ -r "$2" ] || fail "secret $2 is missing, empty or unreadable by uid $(id -u)"
  pw=$(<"$2")
  [ "${#pw}" -ge 16 ] || fail "secret $2 must be at least 16 characters"
  # -env: the password never appears on a command line.
  hash=$(HASH_PW="$pw" bash "$home/plugins/opensearch-security/tools/hash.sh" -env HASH_PW 2>/dev/null | tail -n1)
  [[ "$hash" == \$2* ]] || fail "cannot hash the password of $1"
  printf '%s:\n  hash: "%s"\n  reserved: false\n' "$1" "$hash" >>"$users"
}
add_user admin /run/secrets/os_admin_password
add_user kibanaserver /run/secrets/os_dashboards_password
add_user fluentbit /run/secrets/os_fluentbit_password

export OPENSEARCH_HOME="$home" OPENSEARCH_PATH_CONF="$conf" OPENSEARCH_TMPDIR=/tmp
# Container cgroup stats, no multi-GB heap dump, GC log off (logs/ is a small tmpfs).
export OPENSEARCH_JAVA_OPTS="-Xms$heap -Xmx$heap -Dopensearch.cgroups.hierarchy.override=/ -XX:-HeapDumpOnOutOfMemoryError -Xlog:disable -Xlog:all=warning:stderr:utctime,level,tags"
exec "$home/bin/opensearch" "$@"
