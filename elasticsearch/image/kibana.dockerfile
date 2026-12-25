# syntax=docker/dockerfile:1
# Official kibana image (UBI 9) + CVE fixes, see README "Images and CVEs":
# - OS packages: `microdnf upgrade`. python3 cannot be removed (nss -> crypto-policies-scripts needs it), so the
#   unfixed python3-pip-wheel / expat CVEs stay until Red Hat ships fixes (README "Images and CVEs").
# - App dependencies replaced in place with patched releases (npm registry tarballs, checked by sha256):
#     cross-spawn 7.0.6 -> 7.1.1                      CVE-2026-137197, -137198, -137199
#     dompurify 3.4.17 -> 3.5.0                       CVE-2026-144292
#     minimatch 11.0.4 -> 11.0.7                      CVE-2026-140008
#       (+ @isaacs/nonrecursive-glob-match 1.0.3 -> 1.1.0, required by minimatch 11.0.7)
#     ws 8.21.3 -> 8.23.0                             CVE-2026-140009
#     tar 7.5.22 -> 7.5.24                            CVE-2026-140242. The other 24 tar CVEs are fixed only in 8.x,
#       whose tar.list() is no longer a stream: Fleet (package extraction) would break, so they stay until upstream.
#   Drop a line once the upstream image ships the fixed version (check with scripts/scan.sh).
ARG ELASTIC_VERSION=9.5.7

FROM public.ecr.aws/docker/library/kibana:${ELASTIC_VERSION} AS upstream

# The kibana image has no tar binary: the tarballs are unpacked in a small helper stage.
FROM public.ecr.aws/docker/library/alpine:3.23 AS npm-patches
ADD --chmod=0444 --checksum=sha256:362828f7bf26b4140738209c146c9ba65aa9e1ffa9005a289ac9e24b26fc7c05 \
    https://registry.npmjs.org/cross-spawn/-/cross-spawn-7.1.1.tgz /tmp/cross-spawn.tgz
ADD --chmod=0444 --checksum=sha256:faa5f2bfe2814384b83d6edb4ed66812fbfdb2a654b4d59edd4b12304058ec20 \
    https://registry.npmjs.org/dompurify/-/dompurify-3.5.0.tgz /tmp/dompurify.tgz
ADD --chmod=0444 --checksum=sha256:877674f16f528abb6f7b365bb0551727488f492b9f7c957d18a5caa0bbcded6c \
    https://registry.npmjs.org/minimatch/-/minimatch-11.0.7.tgz /tmp/minimatch.tgz
ADD --chmod=0444 --checksum=sha256:d8eab172188bcaa83b950160fcd7c0b9dc68f44f7c470660e5d7f4c8a437d658 \
    https://registry.npmjs.org/@isaacs/nonrecursive-glob-match/-/nonrecursive-glob-match-1.1.0.tgz /tmp/nrgm.tgz
ADD --chmod=0444 --checksum=sha256:b8bd105a274ae9ca114f8c6ce4d9dbb0c764fe5118ba633c557e1703e297c587 \
    https://registry.npmjs.org/ws/-/ws-8.23.0.tgz /tmp/ws.tgz
ADD --chmod=0444 --checksum=sha256:c6720e7bb10839d1bc01261741b12ec0e5f46d16f15f5e5691ce6bae561d85f6 \
    https://registry.npmjs.org/tar/-/tar-7.5.24.tgz /tmp/tar.tgz
# <tarball>:<path under node_modules/>; the same paths are removed from the app before the copy.
RUN set -e; \
    for entry in cross-spawn:cross-spawn dompurify:dompurify minimatch:minimatch \
                 nrgm:@isaacs/nonrecursive-glob-match ws:ws tar:tar; do \
      dest="/tmp/patched/${entry#*:}"; \
      mkdir -p "$dest"; \
      tar -xzf "/tmp/${entry%%:*}.tgz" -C "$dest" --strip-components=1 --no-same-owner; \
    done

FROM upstream
USER 0
WORKDIR /usr/share/kibana/node_modules
# hadolint ignore=DL3041
RUN microdnf upgrade -y \
 && microdnf clean all \
 && rm -rf cross-spawn dompurify minimatch @isaacs/nonrecursive-glob-match ws tar
COPY --from=npm-patches --chown=1000:0 /tmp/patched/ ./

WORKDIR /usr/share/kibana
COPY --chmod=0444 config/kibana.yml config/kibana.yml
COPY --chmod=0555 image/bin/kibana-entrypoint.sh /usr/local/bin/kibana-entrypoint
COPY --chmod=0555 image/bin/kibana-healthcheck.sh /usr/local/bin/kibana-healthcheck

# kibana user of the upstream image
USER 1000:0
EXPOSE 5601

HEALTHCHECK --interval=15s --timeout=5s --start-period=180s --retries=5 CMD ["kibana-healthcheck"]
ENTRYPOINT ["/bin/tini", "--", "kibana-entrypoint"]
