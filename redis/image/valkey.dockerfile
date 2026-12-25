# syntax=docker/dockerfile:1
# Official Valkey Alpine image (core server only: no search/json/timeseries/bloom modules) + OS patches.
# Single stage on purpose: nothing is compiled, so a build stage would only copy the same files.
# CVE fixes: `apk upgrade`. See README "Images and CVEs".
ARG VALKEY_VERSION=9.2.2
ARG ALPINE_VERSION=3.25

FROM public.ecr.aws/valkey/valkey:${VALKEY_VERSION}-alpine${ALPINE_VERSION}

# The config directory is created here: COPY --chmod would give a directory it creates the file's 0444 mode.
# hadolint ignore=DL3017
RUN apk upgrade --no-cache \
 && install -d -m 0755 /usr/local/etc/valkey

COPY --chmod=0444 config/valkey.conf /usr/local/etc/valkey/valkey.conf
COPY --chmod=0555 image/bin/valkey-entrypoint.sh /usr/local/bin/valkey-entrypoint
COPY --chmod=0555 image/bin/valkey-healthcheck.sh /usr/local/bin/valkey-healthcheck

# valkey user of the upstream image (uid 999, gid 1000); /data is already owned by it.
USER 999:1000
WORKDIR /data
# Default port; override at runtime with VALKEY_PORT (EXPOSE is only metadata).
ENV VALKEY_PORT=7001
EXPOSE 7001

HEALTHCHECK --interval=10s --timeout=5s --start-period=30s --retries=5 CMD ["valkey-healthcheck"]
ENTRYPOINT ["valkey-entrypoint"]
