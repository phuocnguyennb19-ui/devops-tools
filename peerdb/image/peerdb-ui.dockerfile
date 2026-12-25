# syntax=docker/dockerfile:1
# PeerDB UI (Next.js standalone build).
# Stage 1 only supplies the built app (/app: server.js, .next, node_modules traced by Next,
# public). The runtime is rebuilt on a patched Node 24 Alpine image without npm, npx, yarn and
# corepack: every Node.js CVE in the upstream image is in npm's own dependencies, which the app
# never loads at runtime.
# Upstream's entrypoint writes the whole environment (secrets included) to /app/.env.production;
# Next reads process.env directly, so that step is dropped and /app stays read-only.
# Pinned by version only. PEERDB_VERSION must match the tag in .env (compose passes it).
ARG PEERDB_VERSION=v0.37.18

FROM ghcr.io/peerdb-io/peerdb-ui:stable-${PEERDB_VERSION} AS upstream

FROM public.ecr.aws/docker/library/node:24.23.0-alpine3.24
ARG PEERDB_VERSION

LABEL org.opencontainers.image.title="peerdb-ui" \
      org.opencontainers.image.version="${PEERDB_VERSION}" \
      org.opencontainers.image.source="https://github.com/PeerDB-io/peerdb" \
      org.opencontainers.image.licenses="AGPL-3.0"

RUN apk upgrade --no-cache \
 && rm -rf /usr/local/lib/node_modules /usr/local/bin/npm /usr/local/bin/npx \
           /usr/local/bin/corepack /opt/yarn-* /usr/local/bin/yarn /usr/local/bin/yarnpkg

COPY --from=upstream --chown=0:0 /app /app
RUN rm -f /app/entrypoint.sh
COPY --chmod=0555 image/file-env.sh /usr/local/bin/file-env

ENV TZ=UTC \
    NODE_ENV=production \
    NEXT_TELEMETRY_DISABLED=1 \
    PORT=3000 \
    HOSTNAME=0.0.0.0 \
    PEERDB_VERSION_SHA_SHORT=${PEERDB_VERSION}

WORKDIR /app
# The node user (uid 1000) of the base image; it owns nothing under /app.
USER 1000:1000
EXPOSE 3000
# /favicon.ico is outside the auth middleware, so this works with PEERDB_PASSWORD set.
HEALTHCHECK --interval=30s --timeout=5s --start-period=30s --retries=5 \
  CMD ["wget", "-q", "--spider", "http://127.0.0.1:3000/favicon.ico"]
ENTRYPOINT ["/usr/local/bin/file-env"]
CMD ["node", "server.js"]
