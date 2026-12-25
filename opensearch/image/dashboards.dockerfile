# syntax=docker/dockerfile:1
# Official OpenSearch Dashboards image (Amazon Linux 2023) + OS security updates + this stack's config.
ARG DASHBOARDS_VERSION=3.10.0
FROM opensearchproject/opensearch-dashboards:${DASHBOARDS_VERSION}

USER 0
WORKDIR /usr/share/opensearch-dashboards
# hadolint ignore=DL3041
RUN dnf upgrade -y --setopt=install_weak_deps=False \
 && dnf clean all \
 # Demo certificate and key shipped by upstream.
 && rm -f config/opensearch.example.org.*

COPY --chmod=0444 config/dashboards.yml config/opensearch_dashboards.yml
COPY --chmod=0555 image/bin/dashboards-entrypoint.sh /usr/local/bin/dashboards-entrypoint
COPY --chmod=0555 image/bin/dashboards-healthcheck.sh /usr/local/bin/dashboards-healthcheck

USER 1000:1000
EXPOSE 5601
ENTRYPOINT ["dashboards-entrypoint"]
CMD []
