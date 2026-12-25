# syntax=docker/dockerfile:1
# Swagger UI as static files on the official nginx (Alpine), both pinned by version only, see README.
# The swaggerapi/swagger-ui image is used only as the source of the built UI files: at every start it runs as
# root and rewrites files under /usr/share/nginx/html and /etc/nginx (node configurator, envsubst), and enables
# CORS "*", none of which fits a read-only, non-root container. Here:
# - only the files index.html loads are copied (no source maps, no build logs, no ES bundles);
# - swagger-initializer.js is ours (image/swagger-initializer.js): specs from the mounted swagger-config.json,
#   no ?url= / ?configUrl= loading, no external validator;
# - nginx.conf is ours (image/nginx.conf): uid 101, pid/temp in /tmp, security headers, GET only;
# - the nginx entrypoint (docker-entrypoint.d scripts that write config at start) is not used;
# - Alpine packages: `apk upgrade` picks up fixes released after the upstream build.
ARG SWAGGER_UI_VERSION=v5.36.0
ARG NGINX_VERSION=1.31.9-alpine3.24

FROM swaggerapi/swagger-ui:${SWAGGER_UI_VERSION} AS upstream

FROM public.ecr.aws/docker/library/nginx:${NGINX_VERSION}
# hadolint ignore=DL3017
RUN apk upgrade --no-cache \
 && rm -rf /docker-entrypoint.sh /docker-entrypoint.d /etc/nginx/conf.d /etc/nginx/templates \
           /usr/share/nginx/html/*
COPY --from=upstream /usr/share/nginx/html/index.html /usr/share/nginx/html/index.css \
     /usr/share/nginx/html/swagger-ui.css /usr/share/nginx/html/swagger-ui-bundle.js \
     /usr/share/nginx/html/swagger-ui-standalone-preset.js /usr/share/nginx/html/oauth2-redirect.html \
     /usr/share/nginx/html/oauth2-redirect.js /usr/share/nginx/html/favicon-16x16.png \
     /usr/share/nginx/html/favicon-32x32.png /usr/share/nginx/html/
COPY image/swagger-initializer.js /usr/share/nginx/html/swagger-initializer.js
COPY image/nginx.conf /etc/nginx/nginx.conf
# Pre-compressed copies for gzip_static (the upstream image makes them at start, in a writable root).
RUN find /usr/share/nginx/html -type f \( -name '*.js' -o -name '*.css' -o -name '*.html' \) -exec gzip -9 -k {} + \
 && chmod -R a+rX,go-w /usr/share/nginx/html \
 && nginx -t -c /etc/nginx/nginx.conf
USER 101:101
EXPOSE 8080
STOPSIGNAL SIGQUIT
HEALTHCHECK --interval=30s --timeout=5s --start-period=10s --retries=3 \
  CMD ["wget", "-q", "-O", "/dev/null", "http://127.0.0.1:8080/healthz"]
ENTRYPOINT ["nginx", "-g", "daemon off;"]
