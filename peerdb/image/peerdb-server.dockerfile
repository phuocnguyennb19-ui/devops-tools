# syntax=docker/dockerfile:1
# PeerDB server (nexus, Rust): the Postgres-wire SQL interface on 9900.
# Stage 1 only supplies the release binary (statically linked, no CVEs in it at build time);
# the runtime is rebuilt on the same Alpine release with every package upgraded, without curl
# and iputils, and with a fixed non-root uid. Rebuilding the Rust source would only add 20+
# minutes of build time; switch to a source build if Trivy ever reports the binary itself.
# Pinned by version only. PEERDB_VERSION must match the tag in .env (compose passes it).
ARG PEERDB_VERSION=v0.37.18

FROM ghcr.io/peerdb-io/peerdb-server:stable-${PEERDB_VERSION} AS upstream

FROM public.ecr.aws/docker/library/alpine:3.24.4
ARG PEERDB_VERSION

LABEL org.opencontainers.image.title="peerdb-server" \
      org.opencontainers.image.version="${PEERDB_VERSION}" \
      org.opencontainers.image.source="https://github.com/PeerDB-io/peerdb" \
      org.opencontainers.image.licenses="AGPL-3.0"

# postgresql-client provides pg_isready for the healthcheck.
# hadolint ignore=DL3018
RUN apk upgrade --no-cache \
 && apk add --no-cache ca-certificates postgresql-client \
 && addgroup -S -g 1000 peerdb \
 && adduser -S -D -H -u 1000 -G peerdb -h /home/peerdb -s /sbin/nologin peerdb

COPY --from=upstream /home/peerdb/peerdb-server /usr/local/bin/peerdb-server
COPY --chmod=0555 image/file-env.sh /usr/local/bin/file-env

ENV TZ=UTC \
    PEERDB_VERSION_SHA_SHORT=${PEERDB_VERSION} \
    PEERDB_LOG_DIR=/var/log/peerdb \
    PEERDB_MIGRATIONS_DISABLED=true

WORKDIR /tmp
USER 1000:1000
EXPOSE 9900
HEALTHCHECK --interval=15s --timeout=5s --start-period=30s --retries=5 \
  CMD ["pg_isready", "-h", "127.0.0.1", "-p", "9900"]
ENTRYPOINT ["/usr/local/bin/file-env", "/usr/local/bin/peerdb-server"]
