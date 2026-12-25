# syntax=docker/dockerfile:1
# Official Jaeger v2 image (Alpine) + OS patches + the stack's config baked in. Pinned by version only;
# JAEGER_VERSION must match the tag in .env (compose passes it). README "Images and CVEs" lists what stays.
ARG JAEGER_VERSION=2.23.0
FROM jaegertracing/jaeger:${JAEGER_VERSION}

USER 0
# apk upgrade patches fixable Alpine CVEs without waiting for a new upstream tag. Package versions are not
# pinned: Alpine drops old versions from its mirrors, which would break rebuilds.
# hadolint ignore=DL3018
# The directory is created first: COPY --chmod would give a parent it creates the file's mode (no x bit).
RUN apk upgrade --no-cache \
 && install -d -m 0755 /etc/jaeger
COPY --chmod=0444 config/jaeger.yaml /etc/jaeger/config.yaml

USER 10001:10001
EXPOSE 16686 4317 4318 9411 13133
HEALTHCHECK --interval=15s --timeout=5s --start-period=20s --retries=5 \
  CMD ["wget", "-q", "-O", "/dev/null", "http://127.0.0.1:13133/status"]
ENTRYPOINT ["/cmd/jaeger/jaeger-linux"]
CMD ["--config", "file:/etc/jaeger/config.yaml"]
