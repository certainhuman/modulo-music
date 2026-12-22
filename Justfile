# List the available recipes.
default:
    @just --list

# Build the server with the development profile.
build-server:
    cargo build --locked -p modulo-server

# Check the server and shared audio code.
check:
    cargo check --locked -p modulo-server -p modulo-core --all-targets

# Lint the server and shared audio code.
lint:
    cargo clippy --locked -p modulo-server -p modulo-core --all-targets

# Test the server and shared audio code.
test:
    cargo test --locked -p modulo-server -p modulo-core

# Run server integration tests, optionally filtered (for example, imports::).
test-server $filter="":
    cargo test --locked -p modulo-server --test it -- "$filter"

# Format only the given Dart or Rust files.
[positional-arguments]
fmt +files:
    #!/usr/bin/env bash
    set -euo pipefail
    for file in "$@"; do
        case "${file#./}" in
            *.dart)
                dart format -- "$file"
                ;;
            app/rust/*.rs)
                rustfmt --edition 2021 --config skip_children=true -- "$file"
                ;;
            *.rs)
                rustfmt --edition 2024 --config skip_children=true -- "$file"
                ;;
            *)
                printf 'Unsupported file for formatting: %s\n' "$file" >&2
                exit 1
                ;;
        esac
    done

# Analyze the Flutter app.
[working-directory('app')]
check-app:
    flutter analyze

# Run the Flutter widget tests.
[working-directory('app')]
test-app:
    flutter test

# Build the Flutter web app for the server to serve.
[working-directory('app')]
build-web:
    flutter build web --release --no-web-resources-cdn

# Build and serve the web app and server together on localhost.
deploy port="4650": build-web (_serve port "app/build/web")

# Run the server API on localhost without building the web app.
run-server port="4650": (_serve port env("MODULO_WEB_DIR", ""))

_serve $modulo_port $MODULO_WEB_DIR:
    #!/usr/bin/env bash
    set -euo pipefail
    export MODULO_BIND="127.0.0.1:$modulo_port"
    export MODULO_MUSIC_DIR="${MODULO_MUSIC_DIR:-data/local-test/music}"
    export MODULO_DATA_DIR="${MODULO_DATA_DIR:-data/local-test/server}"
    mkdir -p -- "$MODULO_MUSIC_DIR" "$MODULO_DATA_DIR"
    if [[ -z ${MODULO_YTDLP+x} ]] && command -v yt-dlp >/dev/null; then
        export MODULO_YTDLP=yt-dlp
    fi
    exec cargo run --locked -p modulo-server

# Check a running local server.
health $modulo_port="4650":
    @curl --fail --silent --show-error "http://127.0.0.1:$modulo_port/health"
