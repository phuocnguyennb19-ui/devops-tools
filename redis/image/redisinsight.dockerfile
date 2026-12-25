# syntax=docker/dockerfile:1
# redis/redisinsight + CVE fixes, see README "Images and CVEs":
# - OS packages: `apk upgrade` (busybox CVE-2026-140044, openssl CVE-2026-107494 / CVE-2026-124709).
# - npm, npx, corepack and yarn are removed: the app never runs them, and the npm bundle carries
#   brace-expansion, tar and undici CVEs.
# - App dependencies replaced in place with patched releases of the same major version (drop-in: same
#   dependency ranges), tarballs from the npm registry checked by sha256:
#     ws 8.21.1 -> 8.23.0                    CVE-2026-140009
#     engine.io 6.6.11 -> 6.6.13             CVE-2026-137200, CVE-2026-144306 (requires ws ^8.23.0)
#     cross-spawn 7.0.6 -> 7.1.1             CVE-2026-137197, CVE-2026-137198, CVE-2026-137199
#     qs 6.16.0 -> 6.16.1                    CVE-2026-110816
#     @babel/runtime 7.22.10 -> 7.29.17      CVE-2025-27789 (copy nested under broadcast-channel)
#   Drop a line once the upstream image ships the fixed version (check with trivy).
ARG REDISINSIGHT_VERSION=3.10.2

FROM redis/redisinsight:${REDISINSIGHT_VERSION} AS upstream

FROM upstream AS npm-patches
ADD --chmod=0444 --checksum=sha256:b8bd105a274ae9ca114f8c6ce4d9dbb0c764fe5118ba633c557e1703e297c587 \
    https://registry.npmjs.org/ws/-/ws-8.23.0.tgz /tmp/ws.tgz
ADD --chmod=0444 --checksum=sha256:50a920b701ec25e2e829a3dab064d3b9e15b88566681e4f1da1139854d527629 \
    https://registry.npmjs.org/engine.io/-/engine.io-6.6.13.tgz /tmp/engine.io.tgz
ADD --chmod=0444 --checksum=sha256:362828f7bf26b4140738209c146c9ba65aa9e1ffa9005a289ac9e24b26fc7c05 \
    https://registry.npmjs.org/cross-spawn/-/cross-spawn-7.1.1.tgz /tmp/cross-spawn.tgz
ADD --chmod=0444 --checksum=sha256:bdb0e06e5cde7b4d7e0117faa678416bbc2c9287b0672c35c04da2b9de1d3cbf \
    https://registry.npmjs.org/qs/-/qs-6.16.1.tgz /tmp/qs.tgz
ADD --chmod=0444 --checksum=sha256:83d2b5c4a0ebbcbd673ed7c89502d779fb39b1911162f8f0b878930f0eb23de4 \
    https://registry.npmjs.org/@babel/runtime/-/runtime-7.29.17.tgz /tmp/babel-runtime.tgz
# <tarball>:<path under node_modules/>; the same paths are removed from the app before the copy.
RUN set -e; \
    for entry in ws:ws engine.io:engine.io cross-spawn:cross-spawn qs:qs \
                 babel-runtime:broadcast-channel/node_modules/@babel/runtime; do \
      dest="/tmp/patched/${entry#*:}"; \
      mkdir -p "$dest"; \
      tar -xzf "/tmp/${entry%%:*}.tgz" -C "$dest" --strip-components=1; \
    done

FROM upstream
USER 0
WORKDIR /usr/src/app/redisinsight/api/node_modules
# hadolint ignore=DL3017
RUN apk upgrade --no-cache \
 && rm -rf /usr/local/lib/node_modules/npm /usr/local/lib/node_modules/corepack /opt/yarn-v* \
           /usr/local/bin/npm /usr/local/bin/npx /usr/local/bin/corepack /usr/local/bin/yarn /usr/local/bin/yarnpkg \
 && rm -rf ws engine.io cross-spawn qs broadcast-channel/node_modules/@babel/runtime
COPY --from=npm-patches --chown=1001:1001 /tmp/patched/ ./
COPY --chmod=0555 image/bin/redisinsight-entrypoint.sh /usr/local/bin/redisinsight-entrypoint

WORKDIR /usr/src/app
# node user of the upstream image
USER 1000:1000
EXPOSE 5540

HEALTHCHECK --interval=15s --timeout=5s --start-period=60s --retries=5 \
  CMD ["wget", "-q", "-O", "/dev/null", "http://127.0.0.1:5540/api/health"]
ENTRYPOINT ["redisinsight-entrypoint"]
CMD ["node", "redisinsight/api/dist/src/main"]
