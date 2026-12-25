# syntax=docker/dockerfile:1
# Official elasticsearch image (UBI 9) + CVE fixes, see README "Images and CVEs":
# - OS packages: `microdnf upgrade`.
# - Modules removed (ES|QL external data sources, not used by this stack; nothing extends them). Their bundled jars
#   carry CVEs that cannot be patched in place (shaded copies):
#     esql-datasource-iceberg   jackson-core/databind 2.22.2 in parquet-hadoop-bundle (CVE-2026-89407, -89425,
#                               -91776, -91777), guava 33.4.8 in iceberg-bundled-guava (CVE-2026-102554)
#     esql-datasource-gcs       guava 33.4.0-jre (CVE-2026-102554)
# - Jars replaced in place with patched releases (Maven Central, checked by sha256):
#     guava 32.0.1-jre -> 33.7.2-jre, failureaccess 1.0.1 -> 1.0.3   CVE-2026-102554
#       (modules x-pack-identity-provider and x-pack-watcher)
#     owasp-java-html-sanitizer 20211018.2 -> 20260101.1 (+ its java8-shim/java10-shim)   CVE-2025-66021
#       (module x-pack-watcher)
#   Drop a line once the upstream image ships the fixed version (check with scripts/scan.sh).
ARG ELASTIC_VERSION=9.5.7

FROM public.ecr.aws/docker/library/elasticsearch:${ELASTIC_VERSION}

ADD --chmod=0444 --checksum=sha256:b530942257fb935f8b2cfaa5f8eb5bd59c555fd8e8d01b8ce98912e077ea606c \
    https://repo1.maven.org/maven2/com/google/guava/guava/33.7.2-jre/guava-33.7.2-jre.jar /tmp/patch/
ADD --chmod=0444 --checksum=sha256:cbfc3906b19b8f55dd7cfd6dfe0aa4532e834250d7f080bd8d211a3e246b59cb \
    https://repo1.maven.org/maven2/com/google/guava/failureaccess/1.0.3/failureaccess-1.0.3.jar /tmp/patch/
ADD --chmod=0444 --checksum=sha256:f313f1d6ae849a18f5122dbef8126dc379ec86cef2dcf8192b478170c7eaf155 \
    https://repo1.maven.org/maven2/com/googlecode/owasp-java-html-sanitizer/owasp-java-html-sanitizer/20260101.1/owasp-java-html-sanitizer-20260101.1.jar /tmp/patch/
ADD --chmod=0444 --checksum=sha256:b5d5b10afd2ab1899bd9a859d1d7b59b49e438dab18a7c95d85ac71c1329932a \
    https://repo1.maven.org/maven2/com/googlecode/owasp-java-html-sanitizer/java8-shim/20260101.1/java8-shim-20260101.1.jar /tmp/patch/
ADD --chmod=0444 --checksum=sha256:9c20befbc7003af4dee3970fd1f9d01f252d2be9835235509038419fcb68da1d \
    https://repo1.maven.org/maven2/com/googlecode/owasp-java-html-sanitizer/java10-shim/20260101.1/java10-shim-20260101.1.jar /tmp/patch/

USER 0
WORKDIR /usr/share/elasticsearch
# hadolint ignore=DL3041
RUN microdnf upgrade -y \
 && microdnf clean all \
 && rm -rf modules/esql-datasource-iceberg modules/esql-datasource-gcs \
 && for m in x-pack-identity-provider x-pack-watcher; do \
      rm "modules/$m/guava-32.0.1-jre.jar" "modules/$m/failureaccess-1.0.1.jar" \
      && cp /tmp/patch/guava-33.7.2-jre.jar /tmp/patch/failureaccess-1.0.3.jar "modules/$m/"; \
    done \
 && rm modules/x-pack-watcher/owasp-java-html-sanitizer-20211018.2.jar \
 && cp /tmp/patch/owasp-java-html-sanitizer-20260101.1.jar /tmp/patch/java8-shim-20260101.1.jar \
       /tmp/patch/java10-shim-20260101.1.jar modules/x-pack-watcher/ \
 && rm -rf /tmp/patch \
 && install -d -o 1000 -g 0 -m 0770 snapshots

COPY --chmod=0444 config/elasticsearch.yml config/elasticsearch.yml
COPY --chmod=0444 config/jvm.options.d/container.options config/jvm.options.d/container.options
COPY --chmod=0555 image/bin/elasticsearch-entrypoint.sh /usr/local/bin/elasticsearch-entrypoint
COPY --chmod=0555 image/bin/elasticsearch-healthcheck.sh /usr/local/bin/elasticsearch-healthcheck

# elasticsearch user of the upstream image (uid 1000, gid 0); data/ and snapshots/ are owned by it.
USER 1000:0
EXPOSE 9200

HEALTHCHECK --interval=15s --timeout=5s --start-period=120s --retries=5 CMD ["elasticsearch-healthcheck"]
ENTRYPOINT ["/bin/tini", "--", "elasticsearch-entrypoint"]
CMD []
