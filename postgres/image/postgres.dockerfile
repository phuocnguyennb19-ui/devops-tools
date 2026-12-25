# syntax=docker/dockerfile:1
# postgres (Alpine) pinned by version only + CVE fixes, see README "Images and CVEs":
# - Alpine packages: `apk upgrade` picks up fixes released after the upstream build.
# - gosu is only used by docker-entrypoint.sh to drop from root. compose runs the container as uid 70
#   (postgres) from the start, so gosu is never called; removing it drops its Go stdlib CVEs.
# Changing the major version needs a dump/restore (or pg_upgrade): the data directory is per major.
ARG POSTGRES_VERSION=18.7-alpine3.24

FROM public.ecr.aws/docker/library/postgres:${POSTGRES_VERSION}
USER 0
RUN apk upgrade --no-cache \
 && rm -f /usr/local/bin/gosu
USER 70:70
HEALTHCHECK --interval=10s --timeout=5s --start-period=30s --retries=10 \
  CMD ["pg_isready", "-h", "127.0.0.1"]
