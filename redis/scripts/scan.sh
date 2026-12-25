#!/usr/bin/env bash
# Vulnerability scan of the stack's images with trivy.
# `trivy image` fails on the redisinsight image with "archive/tar: invalid tar header" when it reads layers from
# Docker's containerd image store (also with trivy 0.77 and with `docker save` + --input). So every image is
# scanned from its exported filesystem (`docker export` + `trivy rootfs`), which reads the same apk database and
# package.json files: on the upstream redisinsight image it reports the same findings as a registry scan.
#
# Usage: scripts/scan.sh [severity]     (default: HIGH,CRITICAL; e.g. scripts/scan.sh UNKNOWN,LOW,MEDIUM,HIGH,CRITICAL)
# Env:   IMAGE_REGISTRY, IMAGE_TAG (default: read from .env through `docker compose config --images`)
# Exit:  1 when a finding at the given severity is found, so it can gate a build.
set -euo pipefail

severity="${1:-HIGH,CRITICAL}"
cd "$(dirname "$0")/.."

workdir=$(mktemp -d)
trap 'rm -rf "$workdir"' EXIT

# Fail loudly if compose cannot resolve the images (e.g. a bad .env): an empty list must not pass as "clean".
images=$(docker compose --profile insight config --images) || { echo "cannot resolve images from compose.yml/.env" >&2; exit 2; }
[ -n "$images" ] || { echo "compose.yml lists no images" >&2; exit 2; }

found=0
for image in $images; do
  docker image inspect "$image" >/dev/null 2>&1 || { echo "== $image: not built (docker compose build)" >&2; exit 2; }
  rootfs="$workdir/rootfs"
  mkdir -p "$rootfs"
  cid=$(docker create "$image")
  # Device nodes and ownership cannot be recreated as a normal user; they hold no packages, so skip them.
  docker export "$cid" | tar -x -C "$rootfs" 2>/dev/null || true
  docker rm "$cid" >/dev/null
  [ -d "$rootfs/etc" ] || { echo "== $image: export failed" >&2; exit 2; }

  echo "== $image ($severity)"
  if ! trivy rootfs -q --scanners vuln --severity "$severity" --exit-code 1 "$rootfs"; then
    found=1
  fi
  rm -rf "$rootfs"
done
exit "$found"
