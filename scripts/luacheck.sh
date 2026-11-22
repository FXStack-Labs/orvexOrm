#!/bin/sh
# scripts/luacheck.sh [luacheck arguments]
# Runs luacheck 1.2.0 like the CI without a local Lua: builds the image of
# scripts/luacheck/Dockerfile (tag orvex-luacheck:1.2.0-<hash of the Dockerfile and
# rocks.sha256>, so an edited build file gives a new image), then lints the repository on a
# read-only mount. Without arguments it runs `luacheck .` from the repository root.
set -eu
# shellcheck disable=SC1007 # CDPATH= empties CDPATH for this cd only
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
BUILD_DIR="$ROOT/scripts/luacheck"
BUILD_HASH=$(cat "$BUILD_DIR/Dockerfile" "$BUILD_DIR/rocks.sha256" | sha256sum | cut -c1-12)
IMAGE="orvex-luacheck:1.2.0-$BUILD_HASH"
if ! docker image inspect "$IMAGE" >/dev/null 2>&1; then
  docker build -q -t "$IMAGE" "$BUILD_DIR" >/dev/null
fi
[ $# -gt 0 ] || set -- .
exec docker run --rm --user "$(id -u):$(id -g)" -v "$ROOT":/app:ro -w /app "$IMAGE" "$@"
