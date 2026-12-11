FROM caddy:2.11.9-builder-alpine AS builder

ENV GORPOXY=direct

WORKDIR /app

# prepare  build
RUN apk add --no-cache git ca-certificates curl

#  build
RUN go version \
  && xcaddy build \
  --output /usr/bin/caddy \
  # TODO(dns): 换回 github.com/mmhk/caddy-dnspodcn（待其适配 Caddy 2.11.9 / libdns v1）
  --with github.com/caddy-dns/tencentcloud \
  --with github.com/corazawaf/coraza-caddy@v2.6.2

FROM caddy:2.11.9-alpine

ENV WWW_UID=1000
ENV WWW_GID=1000

COPY --from=builder /usr/bin/caddy /usr/bin/caddy
COPY errors.html /etc/caddy/error/error.html
COPY Caddyfile /etc/caddy/Caddyfile

RUN apk --no-cache add shadow tzdata \
  && groupmod -g $WWW_GID www-data \
  && useradd -u $WWW_UID -g $WWW_GID www-data \
  && umask 0000

ENV TZ=Asia/Hong_Kong

USER www-data:www-data
