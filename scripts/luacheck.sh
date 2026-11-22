#!/bin/sh
# scripts/luacheck.sh [luacheck arguments]
# Runs luacheck 1.2.0 like the CI without a local Lua: builds the image of
# scripts/luacheck/Dockerfile once (tag orvex-luacheck:1.2.0), then lints the repository on a
# read-only mount. Without arguments it runs `luacheck .` from the repository root.
set -eu
# shellcheck disable=SC1007 # CDPATH= empties CDPATH for this cd only
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
IMAGE=orvex-luacheck:1.2.0
if ! docker image inspect "$IMAGE" >/dev/null 2>&1; then
  docker build -q -t "$IMAGE" "$ROOT/scripts/luacheck" >/dev/null
fi
[ $# -gt 0 ] || set -- .
exec docker run --rm --user "$(id -u):$(id -g)" -v "$ROOT":/app:ro -w /app "$IMAGE" "$@"
