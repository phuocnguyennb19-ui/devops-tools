# syntax=docker/dockerfile:1
# Official Fluent Bit image (distroless: no shell, so no container healthcheck) + this stack's config.
ARG FLUENT_BIT_VERSION=5.2.2
FROM fluent/fluent-bit:${FLUENT_BIT_VERSION}
COPY --chmod=0444 config/ /fluent-bit/etc/
