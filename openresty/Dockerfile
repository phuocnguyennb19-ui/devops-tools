# syntax=docker/dockerfile:1.7

# Latest OpenResty image revision (Docker Hub, 2026-12-07). Version and digests (multi-arch index) are pinned
# together: when upgrading, change all three (docker buildx imagetools inspect <image:tag>).
ARG OPENRESTY_VERSION=1.31.9.1-2
ARG BUILDER_DIGEST=sha256:b261b945bfd1dd006ea0c2a996653d00d5d43bbc0feefd6e3e87ea700e838f4d
ARG RUNTIME_DIGEST=sha256:604c8c67ac5531f564c4ad282a8c3bb137c5a5ecb6caefb6e4354fae9d96b637

############################
# Stage 1: builder (Lua deps only)
# Only libraries the config actually requires: every extra package is attack surface and scanner noise.
# config/nginx/ and config/lua/ are not baked in: compose (deploy/compose/) bind-mounts them read-only, so config
# is validated against the mounted files (see README.md "Validate").
############################
FROM openresty/openresty:${OPENRESTY_VERSION}-alpine-fat@${BUILDER_DIGEST} AS builder

SHELL ["/bin/ash", "-eo", "pipefail", "-c"]

RUN set -eux; \
    opm get knyar/nginx-lua-prometheus=0.20240525

############################
# Stage 2: runtime (no build tools, non-root)
############################
FROM openresty/openresty:${OPENRESTY_VERSION}-alpine@${RUNTIME_DIGEST} AS runtime

ARG OPENRESTY_VERSION
ARG APP_UID=10001
ARG APP_GID=10001

LABEL org.opencontainers.image.title="OpenResty API Gateway" \
      org.opencontainers.image.description="OpenResty reverse proxy: Host-based routing to backend services" \
      org.opencontainers.image.version="${OPENRESTY_VERSION}"

# Pull Alpine security fixes published after the base image was built,
# add the unprivileged user, drop the image's default port-80 site, and create
# the proxy-cache dir (a volume, owned by app) and the mount points for the
# config and Lua that compose bind-mounts (the root filesystem is read-only).
RUN set -eux; \
    apk upgrade --no-cache; \
    addgroup -S -g "${APP_GID}" app; \
    adduser -S -D -H -u "${APP_UID}" -G app -s /sbin/nologin app; \
    rm -f /etc/nginx/conf.d/default.conf; \
    mkdir -p /var/cache/nginx /etc/nginx/data /opt/app/lua \
      /usr/local/openresty/nginx/conf/conf.d \
      /usr/local/openresty/nginx/conf/snippets; \
    chown app:app /var/cache/nginx

COPY --from=builder /usr/local/openresty/site/lualib/ /usr/local/openresty/site/lualib/

# Files stay root-owned and read-only for the app user.
RUN chmod -R a+rX,go-w \
      /usr/local/openresty/nginx/conf \
      /opt/app/lua \
      /usr/local/openresty/site/lualib

USER ${APP_UID}:${APP_GID}

EXPOSE 8080

STOPSIGNAL SIGQUIT

HEALTHCHECK --interval=30s --timeout=3s --start-period=5s --retries=3 \
    CMD ["wget", "-qO-", "http://127.0.0.1:8080/healthz"]

CMD ["openresty", "-g", "daemon off;"]
