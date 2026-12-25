# syntax=docker/dockerfile:1
# mongo (Ubuntu jammy) pinned by version only + CVE fixes, see README "Images and CVEs":
# - Ubuntu packages: `apt-get upgrade` picks up fixes released after the upstream build.
# - gosu is only used by docker-entrypoint.sh to drop from root. compose runs the containers as uid 999
#   (mongodb) from the start, so gosu is never called; removing it drops its Go stdlib CVEs.
# - js-yaml 3.13.1 -> 3.15.2 (CVE-2026-59869, CVE-2026-84375, GHSA-5p4m-2wfm-xmqj): only dist/js-yaml.js is
#   used (docker-entrypoint.sh parses --config with it); the dist file bundles its dependencies.
# - MongoDB Database Tools 100.20.1 rebuilt from the same tag with golang.org/x/net 0.61.0 -> 0.62.0
#   (CVE-2026-78661). Built with CGO_ENABLED=0 (static, no glibc coupling with the build stage): no GSSAPI /
#   Kerberos auth, which this stack does not use. Drop the stage once the upstream image ships tools built
#   with the fixed x/net (check with trivy).
# A major upgrade goes one major at a time, after
# setFeatureCompatibilityVersion on the old one.
ARG MONGO_VERSION=7.0.50-jammy

FROM public.ecr.aws/docker/library/golang:1.27.3-bookworm AS tools
ARG MONGO_TOOLS_VERSION=100.20.1
ARG MONGO_TOOLS_COMMIT=99fd6bc7140e31e0287a9b4ef7e03194d834c7f0
ADD --checksum=sha256:18de21d82915c912765abc4af809fff7b53505d395559defda6e1546e097b3e9 \
    https://github.com/mongodb/mongo-tools/archive/refs/tags/100.20.1.tar.gz /tmp/mongo-tools.tgz
WORKDIR /src
RUN tar -xzf /tmp/mongo-tools.tgz --strip-components=1 \
 && go get golang.org/x/net@v0.62.0 \
 && go mod vendor \
 && grep -q '^# golang.org/x/net v0.62.0$' vendor/modules.txt
ENV CGO_ENABLED=0
RUN mkdir /out \
 && for t in bsondump mongodump mongoexport mongofiles mongoimport mongorestore mongostat mongotop; do \
      go build -mod=vendor -trimpath -o "/out/$t" \
        -ldflags "-s -w -X main.VersionStr=${MONGO_TOOLS_VERSION} -X main.GitCommit=${MONGO_TOOLS_COMMIT}" \
        "./$t/main" || exit 1; \
    done \
 && /out/mongodump --version

FROM public.ecr.aws/docker/library/mongo:${MONGO_VERSION}
USER 0
# hadolint ignore=DL3005,DL3008
RUN apt-get update \
 && apt-get upgrade -y --no-install-recommends \
 && apt-get clean \
 && rm -rf /var/lib/apt/lists/* /usr/local/bin/gosu /opt/js-yaml/*
ADD --checksum=sha256:7f005cf0b8ee639b4557e0e321dc067c1f2aa0a442d096e03f2ab53353738794 \
    https://registry.npmjs.org/js-yaml/-/js-yaml-3.15.2.tgz /tmp/js-yaml.tgz
RUN tar -xzf /tmp/js-yaml.tgz -C /opt/js-yaml --strip-components=1 package/package.json package/dist/js-yaml.js \
 && rm /tmp/js-yaml.tgz \
 && test -f /js-yaml.js
COPY --from=tools --chmod=0755 /out/ /usr/bin/
COPY --chmod=0555 image/bin/documentdb-entrypoint.sh /usr/local/bin/documentdb-entrypoint
COPY --chmod=0555 image/bin/documentdb-rs-init.sh /usr/local/bin/documentdb-rs-init
COPY --chmod=0555 image/bin/documentdb-healthcheck.sh /usr/local/bin/documentdb-healthcheck
# mongosh (healthcheck) writes its log under HOME.
ENV HOME=/tmp
USER 999:999
HEALTHCHECK --interval=15s --timeout=10s --start-period=40s --retries=10 \
  CMD ["documentdb-healthcheck"]
ENTRYPOINT ["documentdb-entrypoint"]
CMD ["mongod"]
