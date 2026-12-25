# syntax=docker/dockerfile:1.7

# Kong Gateway OSS (Apache-2.0). 3.9.x is the last OSS line on Docker Hub (kong:3.9.5, 2026-12-02).
# Pinned by version tag only; OS-level CVE fixes come from the apt-get upgrade below.
# Not kong/kong-gateway: that is the Enterprise image (different license, UID and entrypoint).
ARG KONG_VERSION=3.9.5

FROM kong:${KONG_VERSION}

ARG KONG_VERSION

LABEL org.opencontainers.image.title="Kong Gateway" \
      org.opencontainers.image.description="Kong Gateway OSS, PostgreSQL mode, hardened for a read-only root filesystem" \
      org.opencontainers.image.version="${KONG_VERSION}"

SHELL ["/bin/bash", "-eo", "pipefail", "-c"]

USER 0

# Pull Ubuntu security fixes published after the base image was built, then create the
# runtime prefix. The root filesystem is read-only at runtime, so Kong writes its generated
# nginx.conf, pid and sockets to KONG_PREFIX, which compose mounts as a tmpfs.
RUN apt-get update; \
    DEBIAN_FRONTEND=noninteractive apt-get upgrade -y --no-install-recommends; \
    apt-get clean; \
    rm -rf /var/lib/apt/lists/* /var/cache/apt/* /var/log/apt /var/log/dpkg.log; \
    mkdir -p /var/run/kong; \
    chown kong:kong /var/run/kong

# Custom plugins: plugins/<name>/{handler,schema}.lua -> /opt/kong-plugins/kong/plugins/<name>/.
# Kept apart from Kong's own tree, root-owned and read-only for the kong user. The path is searched
# before the bundled plugins, so a custom plugin must not reuse a bundled plugin's name.
# A plugin is loaded only when listed in KONG_PLUGINS (env/kong.env, env/kong-migrations.env).
COPY plugins/ /opt/kong-plugins/kong/plugins/
RUN chmod -R a+rX,go-w /opt/kong-plugins

ENV KONG_PREFIX=/var/run/kong \
    KONG_LUA_PACKAGE_PATH="/opt/kong-plugins/?.lua;/opt/kong-plugins/?/init.lua;;"

# UID/GID 1001 is "kong" in kong:3.9.5 (id kong). compose tmpfs mounts use the same IDs.
USER 1001:1001

EXPOSE 8000 8100

STOPSIGNAL SIGQUIT

HEALTHCHECK --interval=15s --timeout=5s --start-period=20s --retries=5 \
    CMD ["kong", "health"]
