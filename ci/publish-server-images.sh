#!/usr/bin/env bash
# Called after docker login, with the checked release archives in $1.
set -euo pipefail
dist=$1
image="ghcr.io/${GITHUB_REPOSITORY,,}"
tags=("$VERSION")
if [[ $VERSION =~ ^([0-9]+\.[0-9]+)\.[0-9]+$ ]]; then
  tags+=("${BASH_REMATCH[1]}" latest)
fi

# Loading both archives must not replace one architecture with the other.
# The release archives use different local tags for that reason.
load_image() {
  local arch=$1 suffix=$2
  local ref="modulo-server:$VERSION$suffix"
  docker load --quiet --input "$dist/modulo-server-$VERSION$suffix.tar.gz"
  docker image inspect "$ref" | jq -e --arg arch "$arch" --arg sha "$GITHUB_SHA" '
    .[0] | .Os == "linux" and .Architecture == $arch and
    .Config.Labels["org.opencontainers.image.revision"] == $sha
  ' >/dev/null
}

push_image() {
  local arch=$1 suffix=$2
  local ref="$image:$VERSION-$arch"
  docker tag "modulo-server:$VERSION$suffix" "$ref"
  # Keep only the runnable manifest, without BuildKit's attestation entries.
  docker push --platform "linux/$arch" "$ref"
  local hash
  hash=$(docker buildx imagetools inspect --raw "$ref" | sha256sum)
  sources+=("$image@sha256:${hash%% *}")
}

check_index() {
  jq -e --arg amd "${sources[0]#*@}" --arg arm "${sources[1]#*@}" '
    [.manifests[] | [.platform.os, .platform.architecture, .digest]] | sort ==
    [["linux", "amd64", $amd], ["linux", "arm64", $arm]]
  ' >/dev/null
}

sources=()
load_image amd64 ""
load_image arm64 -arm64
push_image amd64 ""
push_image arm64 -arm64

# Verify the exact digests before changing any shared tag.
docker buildx imagetools create --dry-run "${sources[@]}" | check_index
targets=()
for tag in "${tags[@]}"; do
  targets+=(-t "$image:$tag")
done
docker buildx imagetools create "${targets[@]}" "${sources[@]}"
for tag in "${tags[@]}"; do
  docker buildx imagetools inspect --raw "$image:$tag" | check_index
  printf -- '- `%s` (linux/amd64, linux/arm64)\n' "$image:$tag" >> "$GITHUB_STEP_SUMMARY"
done
