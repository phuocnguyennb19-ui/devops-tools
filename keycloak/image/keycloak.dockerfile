# syntax=docker/dockerfile:1
# Keycloak pinned by version only (no digest), built as an optimized image with the custom providers baked in:
# the build options of config/keycloak.conf are fixed here and `start --optimized` skips the augmentation step at every start
# (faster, works on a read-only root filesystem). Changing one of them needs a new image, not an .env change.
# Upgrades migrate the database schema one way: back up the keycloak database first (README, Rollback).
ARG KEYCLOAK_VERSION=26.8.2
ARG MAVEN_IMAGE=public.ecr.aws/docker/library/maven:3.9.16-eclipse-temurin-21

# Custom SPI (plugins/otp-authenticator), compiled against the same Keycloak version it runs on.
FROM ${MAVEN_IMAGE} AS plugins
ARG KEYCLOAK_VERSION
WORKDIR /src
COPY plugins/otp-authenticator/pom.xml ./
RUN --mount=type=cache,target=/root/.m2 mvn -B -q -Dkeycloak.version=${KEYCLOAK_VERSION} dependency:go-offline
COPY plugins/otp-authenticator/src ./src
RUN --mount=type=cache,target=/root/.m2 mvn -B -q -Dkeycloak.version=${KEYCLOAK_VERSION} package \
 && cp target/otp-authenticator-1.0.0.jar /otp-authenticator.jar

FROM quay.io/keycloak/keycloak:${KEYCLOAK_VERSION} AS builder
COPY --from=plugins /otp-authenticator.jar /opt/keycloak/providers/otp-authenticator.jar
COPY --chmod=0444 config/keycloak.conf /opt/keycloak/conf/keycloak.conf
RUN /opt/keycloak/bin/kc.sh build

FROM quay.io/keycloak/keycloak:${KEYCLOAK_VERSION}
COPY --from=builder /opt/keycloak/ /opt/keycloak/
COPY --chmod=0555 image/entrypoint.sh /opt/keycloak/bin/entrypoint.sh
USER 1000
EXPOSE 8080 9000
ENTRYPOINT ["/opt/keycloak/bin/entrypoint.sh"]
CMD ["start", "--optimized"]
