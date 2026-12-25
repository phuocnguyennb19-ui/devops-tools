#!/usr/bin/env bash
# Vulnerability scan of the stack's images with trivy.
#
# Usage: scripts/scan.sh [severity]     (default: HIGH,CRITICAL; e.g. scripts/scan.sh UNKNOWN,LOW,MEDIUM,HIGH,CRITICAL)
# Env:   IMAGE_REGISTRY, ELASTIC_VERSION (default: read from .env through `docker compose config --images`)
# Exit:  1 when a finding at the given severity is found, so it can gate a build.
set -euo pipefail

severity="${1:-HIGH,CRITICAL}"
cd "$(dirname "$0")/.."

# Fail loudly if compose cannot resolve the images (e.g. a bad .env): an empty list must not pass as "clean".
images=$(docker compose --profile kibana config --images) || { echo "cannot resolve images from compose.yml/.env" >&2; exit 2; }
[ -n "$images" ] || { echo "compose.yml lists no images" >&2; exit 2; }

found=0
for image in $images; do
  docker image inspect "$image" >/dev/null 2>&1 || { echo "== $image: not built (docker compose build)" >&2; exit 2; }
  echo "== $image ($severity)"
  if ! trivy image -q --image-src docker --scanners vuln --severity "$severity" --exit-code 1 "$image"; then
    found=1
  fi
done
exit "$found"
