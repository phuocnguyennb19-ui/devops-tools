# syntax=docker/dockerfile:1
# Official OpenSearch image (Amazon Linux 2023) + OS security updates + this stack's config.
ARG OPENSEARCH_VERSION=3.10.1
FROM opensearchproject/opensearch:${OPENSEARCH_VERSION}

USER 0
WORKDIR /usr/share/opensearch
# hadolint ignore=DL3041
RUN dnf upgrade -y --setopt=install_weak_deps=False \
 && dnf clean all
# Unused here, and its agent wants a writable install directory.
RUN bin/opensearch-plugin remove opensearch-performance-analyzer

COPY --chown=1000:1000 --chmod=0440 config/opensearch.yml config/opensearch.yml
COPY --chown=1000:1000 --chmod=0440 config/security/ config/opensearch-security/
COPY --chmod=0555 image/bin/opensearch-entrypoint.sh /usr/local/bin/opensearch-entrypoint
COPY --chmod=0555 image/bin/opensearch-healthcheck.sh /usr/local/bin/opensearch-healthcheck

USER 1000:1000
EXPOSE 9200
ENTRYPOINT ["opensearch-entrypoint"]
CMD []
