# syntax=docker/dockerfile:1
# Rebuilt from source: upstream v0.61.1 ships Go 1.25.14 plus x/net, x/crypto, x/text, grpc and
# klauspost/compress versions with HIGH CVEs (compress needs v1.20.2, CVE-2026-116591). libpfm is left out: perf_event metrics are not enabled.
# Drop this stage once an upstream release ships the fixed versions (check with trivy).
FROM public.ecr.aws/docker/library/golang:1.27.5-alpine3.24 AS build
ARG CADVISOR_VERSION=v0.61.1
RUN apk add --no-cache bash=~5 build-base=~0.5 git=~2 linux-headers=~7
WORKDIR /src
RUN git clone --depth 1 --branch "${CADVISOR_VERSION}" https://github.com/google/cadvisor.git .
# The binary is built from the cmd/ module, so the dependency bumps go there.
WORKDIR /src/cmd
RUN go get golang.org/x/net@v0.64.0 google.golang.org/grpc@v1.83.2 github.com/klauspost/compress@v1.20.2 \
 && go mod tidy
WORKDIR /src
RUN VERSION="${CADVISOR_VERSION}" GO_FLAGS="-tags=netgo" ./build/build.sh

# Runs as root: it reads cgroup and /var/lib/docker state of every container on the host.
FROM ghcr.io/google/cadvisor:v0.61.1
# Alpine security fixes (openssl, busybox). The upstream HEALTHCHECK (/usr/bin/healthcheck.sh) is kept.
RUN apk upgrade --no-cache
COPY --from=build /src/_output/cadvisor /usr/bin/cadvisor
