# syntax=docker/dockerfile:1
FROM rust:1-bookworm AS build
WORKDIR /src
# Cache dependencies separately from sources.
COPY Cargo.toml Cargo.lock ./
RUN mkdir src && echo 'fn main() {}' > src/main.rs && echo '' > src/lib.rs \
    && cargo build --release && rm -rf src
COPY . .
RUN touch src/main.rs src/lib.rs && cargo build --release

FROM debian:bookworm-slim
RUN apt-get update && apt-get install -y --no-install-recommends ca-certificates \
    && rm -rf /var/lib/apt/lists/* \
    && useradd --system --uid 10001 --home /app crossword \
    && mkdir -p /app/data /data && chown crossword /data
WORKDIR /app
COPY --from=build /src/target/release/crossword-server /usr/local/bin/crossword-server
COPY seed ./seed
ENV DATABASE_URL=sqlite:///data/crossword.db?mode=rwc \
    BIND_ADDR=0.0.0.0:8080 \
    SEED_ON_START=true \
    BACKUP_DIR=/data/backups \
    RUST_LOG=info
USER crossword
VOLUME ["/data"]
EXPOSE 8080
# The server stops cleanly on SIGTERM (docker stop), finishing open requests.
STOPSIGNAL SIGTERM
HEALTHCHECK --interval=30s --timeout=5s --start-period=20s --retries=3 CMD ["crossword-server", "healthcheck"]
CMD ["crossword-server", "serve"]
