# Pinned: 1.31.9 fixes the 2026-11-18 security release (CVE-2026-123007 etc.)
ARG NGINX_IMAGE=nginx:1.31.9-alpine

# --- stage 1: render the template and fail the build on a broken config ---
FROM ${NGINX_IMAGE} AS validate

COPY default.conf.template /etc/nginx/templates/default.conf.template

RUN WS_PROXY_HOST=http://127.0.0.1:5343 \
    FPM_HOST=127.0.0.1:9000 \
    /docker-entrypoint.sh nginx -t

# --- stage 2: runtime image ---
FROM ${NGINX_IMAGE} AS runtime

ENV WS_PROXY_HOST="http://php:5343" \
   FPM_HOST="php:9000"

COPY default.conf.template /etc/nginx/templates/default.conf.template
