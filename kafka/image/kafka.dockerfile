# syntax=docker/dockerfile:1
# confluentinc/cp-kafka (UBI9 micro: no dnf/microdnf/rpm in the image) + CVE fixes, see README "Images and CVEs":
# - sqlite-libs 3.34.1-11.el9_8 -> 3.34.1-13.el9_9 (CVE-2026-119373, -119379, -119586): upgraded with
#   `dnf --installroot` against a copy of the image's own rpmdb in a UBI9 stage, then the library and the
#   updated rpmdb are copied back. The version is pinned: the build fails when it is no longer the latest
#   in the UBI repo, which is the signal to bump it or drop the stage (once upstream ships the fix).
# - guava 32.0.1-jre -> 33.7.2-jre (+ failureaccess 1.0.3 it requires) in cp-base-java-micro
#   (CVE-2026-102554). Remove when upstream bumps guava.
ARG KAFKA_VERSION=8.4.1

FROM confluentinc/cp-kafka:${KAFKA_VERSION} AS upstream

FROM registry.access.redhat.com/ubi9/ubi:9.9 AS rpmfix
ARG SQLITE_RPM=sqlite-libs-3.34.1-13.el9_9
COPY --from=upstream /var/lib/rpm/ /target/var/lib/rpm/
RUN dnf -y --installroot=/target --releasever=9 --setopt=reposdir=/etc/yum.repos.d \
      --setopt=install_weak_deps=0 --setopt=tsflags=nodocs,noscripts \
      upgrade "${SQLITE_RPM}" \
 && rpm --root=/target -q "${SQLITE_RPM}" \
 && test -f /target/usr/lib64/libsqlite3.so.0.8.6 \
 && dnf clean all

FROM upstream
USER 0
COPY --from=rpmfix /target/usr/lib64/libsqlite3.so.0.8.6 /usr/lib64/libsqlite3.so.0.8.6
COPY --from=rpmfix /target/var/lib/rpm/ /var/lib/rpm/
ADD --chmod=644 --checksum=sha256:b530942257fb935f8b2cfaa5f8eb5bd59c555fd8e8d01b8ce98912e077ea606c \
    https://repo1.maven.org/maven2/com/google/guava/guava/33.7.2-jre/guava-33.7.2-jre.jar \
    /usr/share/java/cp-base-java-micro/
ADD --chmod=644 --checksum=sha256:cbfc3906b19b8f55dd7cfd6dfe0aa4532e834250d7f080bd8d211a3e246b59cb \
    https://repo1.maven.org/maven2/com/google/guava/failureaccess/1.0.3/failureaccess-1.0.3.jar \
    /usr/share/java/cp-base-java-micro/
RUN rm /usr/share/java/cp-base-java-micro/guava-32.0.1-jre.jar \
       /usr/share/java/cp-base-java-micro/failureaccess-1.0.1.jar
COPY --chmod=0555 image/kafka-entrypoint.sh /usr/local/bin/kafka-entrypoint
USER 1000:1000
# ENTRYPOINT resets the inherited CMD: repeat upstream's.
ENTRYPOINT ["/usr/local/bin/kafka-entrypoint"]
CMD ["/etc/confluent/docker/run"]
