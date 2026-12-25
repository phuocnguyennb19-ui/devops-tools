#!/bin/sh
# Loads the keys from the mounted secrets, then runs `weed server` (default), `weed admin` or `weed shell`.
set -eu

fail() { echo "seaweedfs-entrypoint: $*" >&2; exit 1; }

read_secret() { # read_secret <name> <minimum length>
  file=/run/secrets/$1
  { [ -s "$file" ] && [ -r "$file" ]; } || fail "secret $file is missing, empty or unreadable by uid $(id -u)"
  value=$(cat "$file")
  [ "${#value}" -ge "$2" ] || fail "secret $file must be at least $2 characters"
}

# Without S3 keys the gateway would accept every request, so a missing secret stops the container.
read_secret s3_admin_access_key 16; export AWS_ACCESS_KEY_ID="$value"
read_secret s3_admin_secret_key 32; export AWS_SECRET_ACCESS_KEY="$value"
# Required by the gRPC admin calls of the filer and of the S3 gateway.
read_secret filer_jwt_key 32; export WEED_JWT_FILER_SIGNING_KEY="$value"
unset value file

mode=${1:-server}
[ "$#" -eq 0 ] || shift
case "$mode" in
  server)
    [ -w /data ] || fail "/data is not writable by uid $(id -u)"
    # Master, volume server and filer have no login: loopback only. The S3 gateway listens on every interface.
    # Off: Iceberg and Lance catalogs, message queue broker, telemetry to seaweedfs.com.
    exec weed -logtostderr=true server \
      -dir=/data \
      -ip=127.0.0.1 -ip.bind=127.0.0.1 \
      -master.volumeSizeLimitMB="${SEAWEEDFS_VOLUME_SIZE_LIMIT_MB:-1024}" \
      -master.telemetry=false \
      -volume.max=0 \
      -volume.minFreeSpace="${SEAWEEDFS_MIN_FREE_SPACE:-5}" \
      -filer \
      -s3 -s3.ip.bind=0.0.0.0 -s3.port=8333 \
      -s3.port.iceberg=0 -s3.port.lance=0 \
      -mq.broker=false \
      "$@"
    ;;
  admin)
    # Web UI. Runs in the network of the server container, whose master listens on loopback only.
    # Do not set -ip: with a password the UI listens on every interface by default, while the worker gRPC port
    # (22535, no login) stays on loopback. -ip would move both.
    read_secret admin_ui_password 16; export WEED_ADMIN_PASSWORD="$value"
    unset value file
    # .env sizes GOMEMLIMIT for the server; this container is limited to 512m.
    export GOMEMLIMIT=400MiB
    exec weed -logtostderr=true admin -dataDir=/data -master=127.0.0.1:9333 -port=12535 -port.legacy=0 \
      -adminUser=admin -iceberg.port=0 -lance.port=0 "$@"
    ;;
  shell) exec weed shell -master=127.0.0.1:9333 -filer=127.0.0.1:8888 "$@" ;;
  *) fail "unknown command $mode (server, admin, shell)" ;;
esac
