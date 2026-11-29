# syntax=docker/dockerfile:1.19
FROM golang:1.27.3-alpine3.24 AS caddy
ARG CADDY_VERSION=2.11.7

RUN apk -U upgrade
RUN go install github.com/caddyserver/xcaddy/cmd/xcaddy@v0.4.7

WORKDIR /src
ENV XCADDY_GO_BUILD_FLAGS='-trimpath -ldflags "-s -w -extldflags -static" -tags "osusergo,netgo"'
RUN /go/bin/xcaddy build v$CADDY_VERSION --with github.com/ueffel/caddy-brotli

FROM ruby:4.0.10-alpine3.24 AS base
RUN apk add --no-cache -U ca-certificates gcompat jemalloc libpq-dev libxml2 libxslt yaml && \
    update-ca-certificates

ENV BUNDLE_WITHOUT="development:test"
ENV BUNDLER_FORCE_PLATFORM=true
ENV LD_PRELOAD=libjemalloc.so.2
ENV MALLOC_CONF=background_thread:true
ENV RAILS_ENV=production
ENV RUBY_YJIT_ENABLE=1

FROM base AS build
RUN apk add --no-cache --virtual .gem-installdeps build-base \
                                                  git \
                                                  libxml2-dev \
                                                  libxslt-dev \
                                                  linux-headers \
                                                  yaml-dev

COPY Gemfile /app/Gemfile
COPY Gemfile.lock /app/Gemfile.lock

WORKDIR /app

RUN gem update --system && gem install bundler -v $(grep -A 1 "BUNDLED WITH" Gemfile.lock | tail -n 1 | tr -d '[:space:]')
RUN bundle config set --global frozen 1 && \
    bundle install -j $(nproc) --retry 5

COPY . /app
RUN bundle exec bootsnap precompile app/ lib/
RUN mkdir -p tmp/pids tmp/sockets
RUN rm -rf $GEM_HOME/cache && \
    find $GEM_HOME -name "*.c" -delete && \
    find $GEM_HOME -name "*.o" -delete && \
    rm -rf $GEM_HOME/*/doc $GEM_HOME/*/cache/*.gem && \
    apk del .gem-installdeps

FROM base AS runtime

RUN apk add --no-cache curl su-exec tar
RUN addgroup -g 1000 grid && adduser -u 1000 -G grid -s /bin/sh -D grid

COPY --from=build /usr/local/bundle /usr/local/bundle
COPY --chown=grid:grid --from=build /app /app
COPY --from=caddy /src/caddy /usr/local/bin/caddy

WORKDIR /app

ENV PORT=4743
ENV PUMA_SOCKET=/app/tmp/sockets/puma.sock
ENV RACK_ENV=production

ARG GRID_DATA_IMAGE=""
ENV GEO_NAMES_DATABASE=/usr/share/grid/geo_names.sqlite3
ENV GRID_DATA_DIRECTORY=/usr/share/grid
ENV GRID_DATA_IMAGE=$GRID_DATA_IMAGE
ENV OVERTURE_DATABASE=/usr/share/grid/overture.sqlite3
RUN mkdir -p /usr/share/grid

EXPOSE 4743
ENTRYPOINT ["/app/bin/docker-entrypoint"]
CMD ["./web.sh"]
