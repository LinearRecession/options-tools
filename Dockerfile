# Multi-stage Dockerfile for Deribit x Polymarket Screener (V1 — Read-Only)
# Targets:
#   - web (default): Static web UI + allowlisted read-only CORS proxy on port 8080
#   - cli: Native compiled Dart CLI binary (`polymarket_scan`)

FROM dart:stable AS builder

WORKDIR /app

# Install Dart dependencies first for layer caching
COPY pubspec.yaml pubspec.lock ./
RUN dart pub get

# Copy source needed for web release build and CLI compilation
COPY analysis_options.yaml ./
COPY lib ./lib
COPY web ./web
COPY bin ./bin

# Build release static web bundle and native CLI executable
RUN dart run build_runner build --release -o web:docs && \
    dart compile exe bin/polymarket_scan.dart -o /app/polymarket_scan

# ------------------------------------------------------------------------------
# Target: cli — standalone native read-only CLI scanner
# ------------------------------------------------------------------------------
FROM debian:bookworm-slim AS cli

RUN apt-get update && \
    apt-get install -y --no-install-recommends ca-certificates && \
    rm -rf /var/lib/apt/lists/*

WORKDIR /app
COPY --from=builder /app/polymarket_scan /usr/local/bin/polymarket_scan
COPY test/screener/fixtures /app/test/screener/fixtures

ENTRYPOINT ["polymarket_scan"]
CMD ["--assets", "BTC,ETH", "--max-dte", "7", "--format", "json", "--verbose"]

# ------------------------------------------------------------------------------
# Target: web (default) — Static UI + same-origin allowlisted read-only proxy
# ------------------------------------------------------------------------------
FROM node:22-alpine AS web

WORKDIR /app

COPY --from=builder /app/docs ./docs
COPY worker/screener.js ./worker/screener.js
COPY docker/server.mjs ./docker/server.mjs

ENV NODE_ENV=production \
    HOST=0.0.0.0 \
    PORT=8080 \
    ALLOWED_ORIGINS=http://localhost:*,http://127.0.0.1:*,https://*.github.io

EXPOSE 8080

USER node

HEALTHCHECK --interval=15s --timeout=5s --start-period=5s --retries=3 \
  CMD wget -qO- http://127.0.0.1:8080/health >/dev/null 2>&1 || exit 1

CMD ["node", "/app/docker/server.mjs"]
