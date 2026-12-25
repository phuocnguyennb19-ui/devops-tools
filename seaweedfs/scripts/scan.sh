#!/usr/bin/env bash
# Vulnerability scan of the built image with trivy AND grype, every severity, unfixed findings included.
# Two scanners because they disagree: grype found GO-2026-7077 (pkg/sftp) in the upstream image, trivy did not.
#
# Usage: scripts/scan.sh
# Env:   GRYPE_IMAGE (default below; its database is cached in the docker volume grype-db)
# Exit:  0 no finding, 1 at least one finding, 2 the scan itself failed.
set -euo pipefail
cd "$(dirname "$0")/.."

GRYPE_IMAGE=${GRYPE_IMAGE:-anchore/grype:v0.124.0}
fail() { echo "scan: ERROR: $*" >&2; exit 2; }
for tool in docker trivy jq; do command -v "$tool" >/dev/null || fail "$tool is required"; done

image=$(docker compose config --images | sort -u) || fail "cannot resolve the image from compose.yml/.env"
[ -n "$image" ] || fail "compose.yml lists no image"
docker image inspect "$image" >/dev/null 2>&1 || fail "$image is not built (docker compose build)"

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
# An archive, so the grype container needs no access to the docker socket.
docker save "$image" -o "$tmp/image.tar"

trivy image -q --scanners vuln --list-all-pkgs --format json -o "$tmp/trivy.json" --input "$tmp/image.tar" \
  2> "$tmp/trivy.err" & trivy_pid=$!
docker run --rm -v "$tmp/image.tar:/image.tar:ro" -v grype-db:/db -e GRYPE_DB_CACHE_DIR=/db \
  "$GRYPE_IMAGE" -q -o json docker-archive:/image.tar > "$tmp/grype.json" 2> "$tmp/grype.err" & grype_pid=$!
wait "$trivy_pid" || { cat "$tmp/trivy.err" >&2; fail "trivy failed"; }
wait "$grype_pid" || { cat "$tmp/grype.err" >&2; fail "grype failed"; }

# An image the scanner cannot read also has 0 findings: check that the packages of `weed` were seen.
packages=$(jq '[.Results[]? | select(.Type == "gobinary") | .Packages[]?] | length' "$tmp/trivy.json")
[ "$packages" -gt 100 ] || fail "trivy read only $packages Go modules from the image"

{
  jq -r '.Results[]?.Vulnerabilities[]? | ["trivy", .Severity, .PkgName, .InstalledVersion, .VulnerabilityID, (.FixedVersion // "-")] | @tsv' "$tmp/trivy.json"
  jq -r '.matches[] | ["grype", .vulnerability.severity, .artifact.name, .artifact.version, .vulnerability.id, (.vulnerability.fix.versions | join(","))] | @tsv' "$tmp/grype.json"
} | sort -u > "$tmp/findings"

count=$(wc -l < "$tmp/findings" | tr -d ' ')
echo "scan: $image: $count finding(s), $packages Go modules read (trivy + $GRYPE_IMAGE, all severities)"
[ "$count" -eq 0 ] || { column -t "$tmp/findings"; exit 1; }
