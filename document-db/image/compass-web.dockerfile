# syntax=docker/dockerfile:1
# haohanyang/compass-web (Compass in the browser, node:24-slim) pinned by version only + CVE fixes, see README
# "Images and CVEs":
# - Debian packages: `apt-get upgrade` picks up fixes released after the upstream build.
# - npm, npx, corepack and yarn are removed: the app never runs them, and the npm bundle carries its own
#   dependency CVEs.
# - App dependencies replaced in place (drop-in, same major), tarballs from the npm registry checked by sha256
#   (same files as ../redis/image/redisinsight.dockerfile):
#     cross-spawn 7.0.6 -> 7.1.1      CVE-2026-137197, CVE-2026-137198, CVE-2026-137199
#     ws 8.22.1 -> 8.23.0             CVE-2026-140009
# - @fastify/static 8.3.0 -> 10.1.1 (CVE-2026-15074): compass-web only passes `root` and `prefix`, unchanged in
#   v10, and runs fastify 5. Installed by npm (registry integrity checked) with its own dependencies nested
#   under it, so nothing else in the tree changes.
# - /mongo websocket proxy restricted to the hosts of CW_MONGO_URI (image/patches/compass-ws-allowlist.js): upstream
#   proxies to any host:port the browser asks for (SSRF to every service on its networks).
# - Not fixed: mongodb driver 6.22.0 (CVE-2026-126837, fixed only in 7.x) affects mongodb+srv:// URIs only;
#   this image connects with a fixed mongodb:// URI and users cannot add connections. See .trivyignore.yaml.
# - image/bin/compass-entrypoint.sh builds the secret CW_* variables from the mounted secrets.
# Drop a line once the upstream image ships the fixed version (check with trivy).
ARG COMPASS_WEB_VERSION=0.5.2

FROM haohanyang/compass-web:${COMPASS_WEB_VERSION} AS upstream

FROM upstream AS npm-patches
ADD --chmod=0444 --checksum=sha256:b8bd105a274ae9ca114f8c6ce4d9dbb0c764fe5118ba633c557e1703e297c587 \
    https://registry.npmjs.org/ws/-/ws-8.23.0.tgz /tmp/ws.tgz
ADD --chmod=0444 --checksum=sha256:362828f7bf26b4140738209c146c9ba65aa9e1ffa9005a289ac9e24b26fc7c05 \
    https://registry.npmjs.org/cross-spawn/-/cross-spawn-7.1.1.tgz /tmp/cross-spawn.tgz
RUN set -e; \
    for p in ws cross-spawn; do \
      mkdir -p "/tmp/patched/$p"; \
      tar -xzf "/tmp/$p.tgz" -C "/tmp/patched/$p" --strip-components=1; \
    done; \
    npm install --prefix /tmp/static --install-strategy=nested --omit=dev --ignore-scripts --no-audit --no-fund \
      @fastify/static@10.1.1; \
    mkdir -p /tmp/patched/@fastify; \
    mv /tmp/static/node_modules/@fastify/static /tmp/patched/@fastify/static; \
    test "$(node -p 'require("/tmp/patched/@fastify/static/package.json").version')" = 10.1.1
COPY image/patches/compass-ws-allowlist.js /tmp/compass-ws-allowlist.js
RUN mkdir -p /tmp/patched-dist \
 && cp /usr/local/lib/node_modules/compass-web/dist/server.js /tmp/patched-dist/server.js \
 && node /tmp/compass-ws-allowlist.js /tmp/patched-dist/server.js \
 && node --check /tmp/patched-dist/server.js

FROM upstream
USER 0
WORKDIR /usr/local/lib/node_modules/compass-web/node_modules
# hadolint ignore=DL3005,DL3008
RUN apt-get update \
 && apt-get upgrade -y --no-install-recommends \
 && apt-get clean \
 && rm -rf /var/lib/apt/lists/* \
           /usr/local/lib/node_modules/npm /usr/local/lib/node_modules/corepack /opt/yarn-v* \
           /usr/local/bin/npm /usr/local/bin/npx /usr/local/bin/corepack /usr/local/bin/yarn /usr/local/bin/yarnpkg \
 && rm -rf ws cross-spawn @fastify/static
COPY --from=npm-patches --chown=1000:1000 /tmp/patched/ ./
COPY --from=npm-patches --chown=1000:1000 /tmp/patched-dist/server.js ../dist/server.js
COPY --chmod=0555 image/bin/compass-entrypoint.sh /usr/local/bin/compass-entrypoint
WORKDIR /
# node user of the upstream image
ENV HOME=/tmp
USER 1000:1000
EXPOSE 8080
# /healthz is exempt from basic auth.
HEALTHCHECK --interval=30s --timeout=5s --start-period=30s --retries=3 \
  CMD ["curl", "-fsS", "-o", "/dev/null", "http://127.0.0.1:8080/healthz"]
ENTRYPOINT ["compass-entrypoint"]
CMD ["compass-web", "--host", "0.0.0.0"]
