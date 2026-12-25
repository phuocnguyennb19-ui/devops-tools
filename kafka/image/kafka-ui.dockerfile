# syntax=docker/dockerfile:1
# kafbat/kafka-ui (maintained fork of provectuslabs/kafka-ui) + CVE fixes, see README "Images and CVEs".
#
# Base is the upstream main build ce0a7b2 (2026-11-28), pinned by its commit tag: the latest release v1.5.1
# ships spring-webflux 6.2.19 (CVE-2026-47890, CVE-2026-47892, CRITICAL), fixed only in Spring 7, and
# ce0a7b2 is the first build on Spring Boot 4.1.2 / spring-webflux 7.0.10 (kafbat PR #2081). It also
# already carries the patched guava, failureaccess, snappy-java, nimbus-jose-jwt and log4j jars that had
# to be swapped into v1.5.1. Move to the next release tag (v1.6+) once it is out.
#
# Remaining fixes applied here:
# - Alpine packages (busybox, openssl): `apk upgrade` picks up fixes released after the upstream build.
# - org.json 20250107 -> 20260719 inside /api.jar (CVE-2026-59171, MEDIUM). Nested jars must stay
#   STORED (zip -0) for the Spring Boot loader; classpath.idx and layers.idx are renamed to match.
ARG KAFKA_UI_VERSION=ce0a7b2

FROM ghcr.io/kafbat/kafka-ui:${KAFKA_UI_VERSION} AS upstream

FROM public.ecr.aws/docker/library/alpine:3.23.8 AS jarfix
RUN apk add --no-cache zip=~3 unzip=~6
WORKDIR /work
COPY --from=upstream /api.jar api.jar
ADD --checksum=sha256:c243f45f9590c12694a4142ed3f07fc70dfb71e4daebd05ae234bf92a2da92a6 \
    https://repo1.maven.org/maven2/org/json/json/20260719/json-20260719.jar \
    new/BOOT-INF/lib/
# zip -d fails when the entry is missing, so a changed upstream jar list breaks the build instead of
# silently shipping two versions.
RUN zip -q -d api.jar BOOT-INF/lib/json-20250107.jar \
 && unzip -q api.jar BOOT-INF/classpath.idx BOOT-INF/layers.idx -d new \
 && sed -i -e 's/json-20250107\.jar/json-20260719.jar/' new/BOOT-INF/classpath.idx new/BOOT-INF/layers.idx \
 && test "$(grep -c 'json-20260719\.jar' new/BOOT-INF/classpath.idx)" = 1
WORKDIR /work/new
RUN zip -q -0 -X ../api.jar BOOT-INF/lib/*.jar BOOT-INF/classpath.idx BOOT-INF/layers.idx \
 && unzip -tq ../api.jar

FROM upstream
USER 0
RUN apk upgrade --no-cache
COPY --from=jarfix --chmod=644 /work/api.jar /api.jar
USER 100:101
# Context path and port come from the runtime env, so the check follows SERVER_SERVLET_CONTEXT_PATH.
HEALTHCHECK --interval=30s --timeout=5s --start-period=60s --retries=3 \
  CMD ["sh", "-c", "wget -q -O /dev/null \"http://127.0.0.1:${SERVER_PORT:-8080}${SERVER_SERVLET_CONTEXT_PATH%/}/actuator/health\""]
