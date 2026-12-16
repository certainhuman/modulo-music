# syntax=docker/dockerfile:1
#
# The Modulo server, with yt-dlp and ffmpeg beside it. See docs/docker.md.
#
#   docker build -t modulo-server .

ARG RUST_VERSION=1.97
ARG DEBIAN_RELEASE=trixie
# Where yt-dlp is downloaded from: the latest release unless told otherwise.
# See the yt-dlp section below.
ARG YTDLP_RELEASE_URL=https://github.com/yt-dlp/yt-dlp/releases/latest/download
# "on" adds Deno, the JavaScript runtime yt-dlp recommends for YouTube.
ARG DENO=off
# The Flutter release the web app is built with: the app's own.
ARG FLUTTER_VERSION=3.50.0

# --- The server ---------------------------------------------------------------

# cargo-chef splits the build in two: the dependencies, built from the
# manifests and Cargo.lock alone, so that they stay cached while only the
# workspace's own code changes; and then the workspace's own crates.
FROM rust:${RUST_VERSION}-slim-${DEBIAN_RELEASE} AS chef
ARG CARGO_CHEF_VERSION=0.1.78
RUN cargo install cargo-chef --locked --version ${CARGO_CHEF_VERSION}
WORKDIR /src

FROM chef AS planner
COPY . .
RUN cargo chef prepare --recipe-path recipe.json

FROM chef AS builder
COPY --from=planner /src/recipe.json recipe.json
RUN cargo chef cook --release --locked -p modulo-server --recipe-path recipe.json
COPY . .
RUN cargo build --release --locked -p modulo-server \
 && install -D target/release/modulo-server /out/modulo-server

# --- ffmpeg -------------------------------------------------------------------

# yt-dlp needs ffmpeg and ffprobe to turn what YouTube sends into an audio
# file, and the server decodes with ffmpeg what it cannot measure the loudness
# of by itself, such as Opus. Debian's ffmpeg brings nearly 500 MB of
# libraries for video, graphics and the like; this one is built with
# ffmpeg's own codecs and formats only, every audio one among them, and is
# about 30 MB. Two libraries are added: libopus, which the server converts
# songs with for connections too slow for them as they are (`?max_kbps=`)
# and for Opus downloads from a share link, as ffmpeg's own Opus encoder is
# experimental and poor at those bitrates; and libmp3lame, for MP3
# downloads from a share link, as ffmpeg has no MP3 encoder of its own.
#
# To move to a newer release, check its signature as https://ffmpeg.org/download.html
# describes, then change both arguments.
#
# It is built on the Rust image, which is on the same Debian release as the
# image that runs it and already has a C compiler: that saves downloading
# Debian's build tools all over again.
FROM rust:${RUST_VERSION}-slim-${DEBIAN_RELEASE} AS ffmpeg
ARG FFMPEG_VERSION=9.0.2
ARG FFMPEG_SHA256=8c3850283eb25fa026482078a04051e0be17347b09ef81a0849bec15a96e002e
RUN apt-get update \
 && apt-get install -y --no-install-recommends curl libmp3lame-dev libopus-dev make nasm pkg-config xz-utils \
 && rm -rf /var/lib/apt/lists/*
WORKDIR /build
RUN curl -fsSL -o ffmpeg.tar.xz "https://ffmpeg.org/releases/ffmpeg-${FFMPEG_VERSION}.tar.xz" \
 && echo "${FFMPEG_SHA256}  ffmpeg.tar.xz" | sha256sum --check --strict - \
 && tar -xf ffmpeg.tar.xz --strip-components=1 \
 && ./configure --prefix=/opt/ffmpeg --enable-shared --disable-static \
      --disable-autodetect --disable-avdevice --disable-network --enable-libopus --enable-libmp3lame \
      --disable-ffplay --disable-doc --disable-debug \
 && make -j"$(nproc)" \
 && make install \
 && rm -rf /opt/ffmpeg/include /opt/ffmpeg/lib/pkgconfig /opt/ffmpeg/share \
 && strip --strip-unneeded /opt/ffmpeg/bin/* /opt/ffmpeg/lib/*.so.*

# --- yt-dlp -------------------------------------------------------------------

# yt-dlp's standalone build, which carries its own Python. The download is
# checked for a newer one each time the image is built, so rebuilding picks up
# a new release by itself; its checksum is checked below.
FROM scratch AS ytdlp-amd64
ARG YTDLP_RELEASE_URL
ADD ${YTDLP_RELEASE_URL}/yt-dlp_linux /yt-dlp

FROM scratch AS ytdlp-arm64
ARG YTDLP_RELEASE_URL
ADD ${YTDLP_RELEASE_URL}/yt-dlp_linux_aarch64 /yt-dlp

FROM ytdlp-${TARGETARCH} AS ytdlp

# --- Deno, if asked for -------------------------------------------------------

# Without a JavaScript runtime yt-dlp still finds YouTube's audio today, but
# warns that this is deprecated and that some formats may be missing. Deno
# adds about 90 MB, so it is left out unless DENO=on.
FROM debian:${DEBIAN_RELEASE}-slim AS deno-off
RUN mkdir /out

FROM debian:${DEBIAN_RELEASE}-slim AS deno-on
ARG TARGETARCH
RUN apt-get update \
 && apt-get install -y --no-install-recommends ca-certificates curl unzip \
 && rm -rf /var/lib/apt/lists/*
WORKDIR /build
RUN case "${TARGETARCH}" in \
      amd64) zip=deno-x86_64-unknown-linux-gnu.zip ;; \
      arm64) zip=deno-aarch64-unknown-linux-gnu.zip ;; \
    esac \
 && curl -fsSLO "https://github.com/denoland/deno/releases/latest/download/${zip}" \
 && curl -fsSLO "https://github.com/denoland/deno/releases/latest/download/${zip}.sha256sum" \
 && sha256sum --check --strict "${zip}.sha256sum" \
 && unzip -q "${zip}" -d /out

FROM deno-${DENO} AS deno

# --- What runs ----------------------------------------------------------------

# --- The web app -------------------------------------------------------------
# Flutter from its own repository. The web build is the same for every
# platform, so it is made on the builder's own. The Rust bridge is not
# needed: it has no web platform, and the web build never loads it.
FROM --platform=$BUILDPLATFORM debian:${DEBIAN_RELEASE}-slim AS web
ARG FLUTTER_VERSION
RUN apt-get update \
 && apt-get install -y --no-install-recommends brotli ca-certificates curl git unzip xz-utils \
 && rm -rf /var/lib/apt/lists/*
# Flutter runs as a user of its own, as it asks to. As root, it unpacks its
# downloads keeping their owners' IDs, which a rootless BuildKit cannot give
# files, and the build fails.
RUN useradd --create-home --shell /bin/bash flutter \
 && install -d -o flutter -g flutter /opt/flutter /src/app
USER flutter
RUN git clone --depth 1 --branch "${FLUTTER_VERSION}" https://github.com/flutter/flutter.git /opt/flutter
ENV PATH=/opt/flutter/bin:${PATH} \
    FLUTTER_SUPPRESS_ANALYTICS=true
RUN flutter --disable-analytics >/dev/null \
 && flutter precache --web --no-android --no-ios --no-linux --no-windows --no-macos
WORKDIR /src/app
# The packages first, in a layer that changes only with them.
COPY --chown=flutter:flutter app/pubspec.yaml app/pubspec.lock ./
COPY --chown=flutter:flutter app/rust_builder/ rust_builder/
RUN flutter pub get
COPY --chown=flutter:flutter app/ ./
# --no-web-resources-cdn: CanvasKit and the fonts come from the server, not
# from Google, so the page loads on a network without the internet. The
# compressed copies beside each file are what the server sends a browser
# that takes them.
RUN flutter build web --release --no-web-resources-cdn \
 && find build/web -type f \( -name '*.js' -o -name '*.mjs' -o -name '*.wasm' \
      -o -name '*.json' -o -name '*.html' -o -name '*.css' -o -name '*.otf' \
      -o -name '*.ttf' -o -name '*.svg' \) \
      -exec gzip -k9 {} + -exec brotli -k {} +

FROM debian:${DEBIAN_RELEASE}-slim AS runtime

# - ca-certificates: MusicBrainz, ListenBrainz, LRCLIB, the Cover Art Archive
#   and YouTube are all reached over HTTPS, checked against the system's
#   certificates.
# - tini: runs as process 1, passing signals on to the server and reaping
#   the processes yt-dlp leaves behind.
# - libopus0 and libmp3lame0: the bundled ffmpeg's Opus and MP3 encoders.
RUN apt-get update \
 && apt-get install -y --no-install-recommends ca-certificates libmp3lame0 libopus0 tini \
 && rm -rf /var/lib/apt/lists/*

COPY --from=ffmpeg /opt/ffmpeg /opt/ffmpeg
RUN echo /opt/ffmpeg/lib > /etc/ld.so.conf.d/ffmpeg.conf && ldconfig

# The server runs as an ordinary user, `modulo` (1000:1000) unless another is
# given at run time (`user:` in Compose, `--user`), such as the owner of
# folders on a NAS. That user needs write access to the mounted data and
# music folders and to yt-dlp's folder for in-place updates. A new Docker
# volume inherits the permissions of its mount point.
RUN groupadd --gid 1000 modulo \
 && useradd --uid 1000 --gid 1000 --create-home --shell /usr/sbin/nologin modulo \
 && install -d -m 0777 /data /music /opt/yt-dlp

COPY --from=deno /out/ /usr/local/bin/

# Asks the server's /health route, without needing curl in the image.
COPY --chmod=755 <<'EOF' /usr/local/bin/modulo-healthcheck
#!/bin/bash
set -eu
exec 3<>"/dev/tcp/127.0.0.1/${MODULO_BIND##*:}"
printf 'GET /health HTTP/1.0\r\nHost: localhost\r\n\r\n' >&3
read -r -t 5 _ status _ <&3
[ "${status}" = 200 ]
EOF

ARG YTDLP_RELEASE_URL
ARG TARGETARCH
ADD ${YTDLP_RELEASE_URL}/SHA2-256SUMS /opt/yt-dlp/SHA2-256SUMS
# Writable by every user, like its folder, so that `yt-dlp -U` works whoever
# the server runs as.
COPY --from=ytdlp --chmod=777 /yt-dlp /opt/yt-dlp/yt-dlp
RUN case "${TARGETARCH}" in \
      amd64) asset=yt-dlp_linux ;; \
      arm64) asset=yt-dlp_linux_aarch64 ;; \
    esac \
 && sum="$(awk -v asset="${asset}" '$2 == asset { print $1 }' /opt/yt-dlp/SHA2-256SUMS)" \
 && test -n "${sum}" \
 && echo "${sum}  /opt/yt-dlp/yt-dlp" | sha256sum --check --strict - \
 && rm /opt/yt-dlp/SHA2-256SUMS

COPY --from=builder /out/modulo-server /usr/local/bin/modulo-server
# Owned by root, so that the server, whatever its user, cannot change them.
COPY --from=web --chown=root:root /src/app/build/web /usr/share/modulo/web

# XDG_CACHE_HOME: where yt-dlp (and Deno) keep their caches, writable whatever
# the user, since a user given at run time may have no home folder.
ENV PATH=/opt/yt-dlp:/opt/ffmpeg/bin:${PATH} \
    MODULO_BIND=0.0.0.0:4650 \
    MODULO_DATA_DIR=/data \
    MODULO_MUSIC_DIR=/music \
    MODULO_YTDLP=/opt/yt-dlp/yt-dlp \
    MODULO_FFMPEG=/opt/ffmpeg/bin/ffmpeg \
    MODULO_WEB_DIR=/usr/share/modulo/web \
    NO_COLOR=1 \
    XDG_CACHE_HOME=/tmp/cache

USER modulo
WORKDIR /data
EXPOSE 4650

# The server shuts down cleanly on Ctrl+C, that is SIGINT, which tini passes
# on; it does not yet listen for SIGTERM, Docker's usual signal.
STOPSIGNAL SIGINT

HEALTHCHECK --interval=30s --timeout=5s --start-period=20s --retries=3 \
  CMD ["modulo-healthcheck"]

# A directory in the container layer would lose the library on recreation.
COPY --chmod=755 <<'EOF' /usr/local/bin/modulo-entrypoint
#!/bin/sh
if [ "$1" = modulo-server ] && ! awk -v path="$MODULO_MUSIC_DIR" '
  $5 == path && $6 ~ /^rw(,|$)/ { found=1 }
  END { exit !found }
' /proc/self/mountinfo; then
  echo "Mount a writable music folder at $MODULO_MUSIC_DIR. Mount read-only collections in subfolders." >&2
  exit 1
fi
exec "$@"
EOF

ENTRYPOINT ["/usr/bin/tini", "--", "/usr/local/bin/modulo-entrypoint"]
CMD ["modulo-server"]
