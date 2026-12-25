# syntax=docker/dockerfile:1
# Runs as root: it must open the host's docker.sock (root:docker 0660).
FROM ghcr.io/tecnativa/docker-socket-proxy:v0.5.0
# Alpine security fixes (openssl, musl, pcre2, zlib, busybox).
RUN apk upgrade --no-cache
