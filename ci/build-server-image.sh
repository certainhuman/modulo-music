#!/usr/bin/env bash
# Build and test on the target architecture. Run from the release checkout.
set -euo pipefail

arch=$1
version=$2
case "$arch" in
  amd64) suffix= ;;
  arm64) suffix=-arm64 ;;
  *) exit 1 ;;
esac
image="modulo-server:$version$suffix"
revision=$(git rev-parse HEAD)
docker build --platform "linux/$arch" --progress plain --tag "$image" \
  --label "org.opencontainers.image.title=Modulo server" \
  --label "org.opencontainers.image.description=Modulo, your own music server, with yt-dlp, ffmpeg and the web app inside." \
  --label "org.opencontainers.image.source=$GITHUB_SERVER_URL/$GITHUB_REPOSITORY" \
  --label "org.opencontainers.image.version=$version" \
  --label "org.opencontainers.image.revision=$revision" \
  --label "org.opencontainers.image.licenses=MIT" \
  .

container=$(docker run -d --network none --tmpfs /music:rw,mode=1777 "$image")
cleanup() {
  docker rm -f "$container" >/dev/null
  docker image rm "$image" >/dev/null
}
trap cleanup EXIT
for _ in {1..30}; do
  if docker exec "$container" modulo-healthcheck 2>/dev/null; then break; fi
  sleep 1
done
docker exec "$container" modulo-healthcheck
docker exec "$container" test -s /usr/share/modulo/web/index.html
docker exec "$container" ffmpeg -version
docker exec "$container" yt-dlp --version

mkdir -p dist
docker save "$image" | gzip -1 > "dist/modulo-server-$version$suffix.tar.gz"
