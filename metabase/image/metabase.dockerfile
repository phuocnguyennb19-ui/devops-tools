# syntax=docker/dockerfile:1
# Metabase OSS on a minimal (jlinked) JRE, non-root from the first process.
# Stage 1 only supplies the release artifacts (metabase.jar and the CA files Metabase ships);
# the runtime is a jlinked Temurin JRE (same release upstream uses) on Alpine, without bash, curl,
# the CJK/Arabic/Thai font sets or the root entrypoint that drops privileges with su.
# Pinned by version only. METABASE_VERSION must match the tag in .env (compose passes it).
ARG METABASE_VERSION=v0.65.9.1

FROM metabase/metabase:${METABASE_VERSION} AS upstream

# Stage 2 swaps vendored libraries that have a fixed release but no Metabase release yet.
# org.json 20250517 -> 20260814 (CVE-2026-59171): same 31 classes, checksum from Maven Central.
# Only top-level org/json/*.class is replaced: org/json/simple (json-simple) and GraalVM's shaded
# copy are other libraries. Remove this patch once METABASE_VERSION ships org.json >= 20260719.
FROM public.ecr.aws/docker/library/eclipse-temurin:25.0.5.1_2-jre-alpine-3.24 AS patch
SHELL ["/bin/ash", "-eo", "pipefail", "-c"]
# hadolint ignore=DL3018
RUN apk add --no-cache zip
WORKDIR /work
COPY --from=upstream /app/metabase.jar metabase.jar
ADD --checksum=sha256:7dd2de1533e766e2b6c07d8194da85145ad313a167a4760050f5c9b6839604fe \
    https://repo1.maven.org/maven2/org/json/json/20260814/json-20260814.jar org-json.jar
RUN unzip -l metabase.jar | awk '{print $4}' | grep -E '^org/json/[^/]+\.class$' > old-classes.txt \
 && test "$(wc -l < old-classes.txt)" -eq 31 \
 && zip -q -d metabase.jar -@ < old-classes.txt \
 && zip -q -d metabase.jar 'META-INF/maven/org.json/json/*' \
 && unzip -q org-json.jar 'org/json/*' 'META-INF/maven/org.json/json/*' -d lib
WORKDIR /work/lib
RUN zip -q -r ../metabase.jar org/json META-INF/maven/org.json
WORKDIR /work
RUN unzip -p metabase.jar META-INF/maven/org.json/json/pom.properties | grep -qx 'version=20260814' \
 && test "$(unzip -l metabase.jar | awk '{print $4}' | grep -cE '^org/json/[^/]+\.class$')" -eq 31

# Size: drop what a Linux server never loads (~60 MB of the 710 MB jar): frontend source maps
# (browsers fetch them only with devtools open; a 404 there is harmless) and native libraries
# for Windows, macOS, FreeBSD and Android. Linux natives for every arch stay, so the jar still
# runs on amd64 and arm64 hosts. zip -d fails if a pattern matches nothing: a changed jar layout
# fails the build instead of shipping silently unstripped.
RUN zip -q -d metabase.jar 'frontend_client/*.map' \
      '*.dll' '*.dylib' '*.jnilib' \
      'META-INF/resources/darwin/*' 'META-INF/resources/windows/*' \
      'org/sqlite/native/Windows/*' 'org/sqlite/native/Mac/*' 'org/sqlite/native/FreeBSD/*' \
      'org/sqlite/native/Linux-Android/*' \
 && unzip -tq metabase.jar

# Size: a JRE with only the modules Metabase needs (~73 MB instead of 187 MB). The list is
# `jdeps --print-module-deps` on metabase.jar (minus jdk.javadoc/jdk.jdi, which the upstream JRE
# lacks too) plus modules loaded by name at runtime: charsets, locales, PKCS#11/DNS/zipfs
# providers, JFR management, xml.dom. Re-run jdeps when METABASE_VERSION changes.
FROM public.ecr.aws/docker/library/eclipse-temurin:25.0.5.1_2-jdk-alpine-3.24 AS jre
RUN jlink --output /jre --strip-debug --no-man-pages --no-header-files --compress=zip-6 \
      --add-modules java.base,java.compiler,java.datatransfer,java.desktop,java.instrument,java.logging,java.management,java.naming,java.net.http,java.prefs,java.rmi,java.scripting,java.security.jgss,java.security.sasl,java.sql,java.sql.rowset,java.transaction.xa,java.xml,java.xml.crypto,jdk.charsets,jdk.crypto.cryptoki,jdk.dynalink,jdk.httpserver,jdk.internal.vm.ci,jdk.jfr,jdk.localedata,jdk.management,jdk.management.jfr,jdk.naming.dns,jdk.net,jdk.security.auth,jdk.security.jgss,jdk.unsupported,jdk.xml.dom,jdk.zipfs \
 && /jre/bin/java -Xshare:dump -version >/dev/null

# Runtime: the Alpine release the Temurin image is built on, with the jlinked JRE. Of Temurin's
# packages only those the JVM uses are kept (fonts, fontconfig, tzdata, CA bundle); coreutils,
# openssl, p11-kit and musl-locales served its cacert entrypoint, which this image replaces.
FROM public.ecr.aws/docker/library/alpine:3.24.4

ENV JAVA_HOME=/opt/java/openjdk \
    PATH=/opt/java/openjdk/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin \
    LANG=en_US.UTF-8 LANGUAGE=en_US:en LC_ALL=en_US.UTF-8
COPY --from=jre /jre $JAVA_HOME

ARG METABASE_VERSION
# Fonts used when Metabase renders PNG/PDF for subscriptions and alerts. Add font-noto-cjk etc.
# here if dashboards contain CJK, Arabic or Thai text.
ARG FONT_PACKAGES="ttf-dejavu font-noto"

LABEL org.opencontainers.image.title="metabase" \
      org.opencontainers.image.version="${METABASE_VERSION}" \
      org.opencontainers.image.source="https://github.com/metabase/metabase" \
      org.opencontainers.image.licenses="AGPL-3.0"

# busybox ash supports pipefail: a failing keytool -list must fail the build, not pass silently.
SHELL ["/bin/ash", "-eo", "pipefail", "-c"]

# apk upgrade patches fixable Alpine CVEs without waiting for a new base tag. Package versions
# are not pinned: Alpine drops old versions from its mirrors, which would break rebuilds.
# hadolint ignore=DL3018
RUN apk upgrade --no-cache \
 && apk add --no-cache fontconfig ${FONT_PACKAGES} tzdata ca-certificates \
 && addgroup -S -g 2000 metabase \
 && adduser -S -D -H -u 2000 -G metabase -h /nonexistent -s /sbin/nologin metabase \
 && mkdir -m 0750 /plugins \
 && chown metabase:metabase /plugins

COPY --from=patch /work/metabase.jar /app/metabase.jar
COPY --from=upstream /app/certs/ /app/certs/

# Same trust-store changes as the upstream image, applied to the JVM store Metabase uses:
# distrust emSign ECC Root CA - G3 and the compromised eMudhra intermediates (blocked.certs),
# and trust the AWS RDS and Azure (DigiCert Global Root G2) CAs for database connections.
# Upstream imports only the first certificate of the RDS bundle; every certificate is imported here.
# "changeit" is the JDK's public default store password, not a secret.
RUN set -eu; \
    store="$JAVA_HOME/lib/security/cacerts"; \
    keytool -list -v -keystore "$store" -storepass changeit \
      | awk '/^Alias name:/{a=substr($0,13)} /^Owner: CN=emSign ECC Root CA - G3,/{print a}' \
      | while read -r alias; do keytool -delete -keystore "$store" -storepass changeit -alias "$alias"; done; \
    cat /app/certs/blocked.certs >> "$JAVA_HOME/lib/security/blocked.certs"; \
    mkdir /tmp/rds; \
    awk '/BEGIN CERTIFICATE/{n++} n>0{print > ("/tmp/rds/" n ".pem")}' /app/certs/rds-combined-ca-bundle.pem; \
    for pem in /tmp/rds/*.pem; do \
      keytool -importcert -noprompt -keystore "$store" -storepass changeit \
        -alias "aws-rds-$(basename "$pem" .pem)" -file "$pem" >/dev/null; \
    done; \
    keytool -importcert -noprompt -keystore "$store" -storepass changeit \
      -alias azure-digicert-global-root-g2 -file /app/certs/DigiCertGlobalRootG2.crt.pem; \
    rm -rf /tmp/rds

COPY --chmod=0555 image/docker-entrypoint.sh /app/docker-entrypoint.sh
# Extra drivers (see plugins/README.md); the entrypoint copies them into MB_PLUGINS_DIR.
COPY plugins/ /app/plugins/

ENV MB_JETTY_HOST=0.0.0.0 \
    MB_JETTY_PORT=3000 \
    MB_PLUGINS_DIR=/plugins \
    FC_LANG=en-US \
    LC_CTYPE=en_US.UTF-8

WORKDIR /app
USER 2000:2000
EXPOSE 3000
HEALTHCHECK --interval=30s --timeout=5s --start-period=3m --retries=5 \
  CMD ["/bin/sh", "-c", "wget -qO- http://127.0.0.1:3000/api/health | grep -q '\"status\":\"ok\"'"]
ENTRYPOINT ["/app/docker-entrypoint.sh"]
