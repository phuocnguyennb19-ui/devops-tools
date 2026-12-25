# syntax=docker/dockerfile:1
# Docker official ClickHouse image (Ubuntu) + OS security updates + this stack's config.
ARG CLICKHOUSE_VERSION=26.8.61.11
FROM public.ecr.aws/docker/library/clickhouse:${CLICKHOUSE_VERSION}

USER 0
# The base image keeps ClickHouse's apt repo: without the hold, upgrade replaces the pinned server with the newest
# release, whose postinst then waits forever for a password.
RUN apt-mark hold clickhouse-client clickhouse-common-static clickhouse-server \
 && apt-get update \
 && DEBIAN_FRONTEND=noninteractive apt-get upgrade -y --no-install-recommends \
 && rm -rf /var/lib/apt/lists/*

COPY --chmod=0444 config/server.xml /etc/clickhouse-server/config.d/devops-stacks.xml
COPY --chmod=0444 config/users.xml /etc/clickhouse-server/users.d/devops-stacks.xml
COPY --chmod=0555 image/bin/clickhouse-entrypoint.sh /usr/local/bin/clickhouse-entrypoint
COPY --chmod=0555 image/bin/clickhouse-healthcheck.sh /usr/local/bin/clickhouse-healthcheck

USER 101:101
EXPOSE 8123 9000
ENTRYPOINT ["clickhouse-entrypoint"]
CMD []
