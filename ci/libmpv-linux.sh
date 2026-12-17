#!/usr/bin/env bash
# Puts libmpv in the Linux app's bundle, given as the only argument:
# lib/libmpv.so.2, and its licenses in share/licenses/libmpv. media_kit
# leaves libmpv to the system on Linux, which many don't have, so the app
# brings its own (see docs/playback.md). Built by libmpv-linux/build.sh in
# a container, for the machine this runs on, and kept in
# $MODULO_LIBMPV_CACHE until the build script or its image changes.
set -euo pipefail

bundle=$1
here=$(cd "$(dirname "$0")" && pwd)
repo=$(cd "$here/.." && pwd)
# AlmaLinux 9: glibc 2.34, as the app. The digest is for every platform.
image=almalinux:9@sha256:02df05719ef287ebd0df0a1eedb9172a00bd70703aed7b25660e426b8e0d6047

arch=$(uname -m)
key=$({ echo "$image"; cat "$here/libmpv-linux/build.sh" "$here/libmpv-linux/check.py"; } |
  sha256sum | cut -c1-16)
root=${MODULO_LIBMPV_CACHE:-$HOME/.cache/modulo-release/libmpv}
cache=$root/$arch-$key

if [ -f "$cache/libmpv.so.2" ]; then
  echo "libmpv for $arch from the cache ($key)."
else
  echo "Building libmpv for $arch ($key)."
  mkdir -p "$root"
  out=$(mktemp -d "$root/.build-XXXXXX")
  trap 'rm -rf "$out"' EXIT
  docker run --rm --pull missing -e OWNER="$(id -u):$(id -g)" \
    -v "$here/libmpv-linux:/build:ro" -v "$repo/fixtures/audio:/fixtures:ro" \
    -v "$out:/out" "$image" bash /build/build.sh /out
  # Builds made by an earlier script are of no more use.
  find "$root" -mindepth 1 -maxdepth 1 -name "$arch-*" -exec rm -rf {} +
  mv "$out" "$cache"
  trap - EXIT
fi

install -D -m 0644 "$cache/libmpv.so.2" "$bundle/lib/libmpv.so.2"
mkdir -p "$bundle/share/licenses/libmpv"
cp -R "$cache/licenses/." "$bundle/share/licenses/libmpv/"
