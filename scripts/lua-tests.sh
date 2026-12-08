#!/bin/sh
# scripts/lua-tests.sh [suite.lua ...]
# Runs the Lua suites like the CI (every tests/test_*.lua by default) in the Lua 5.4 image
# pinned by digest in driver/tests/docker/compose.yml, so no local Lua is needed and a new
# Lua 5.4.x never changes the runtime without a commit. Prints FAIL <suite> per failure and
# exits 1 if any failed. ORVEX_LUA_VERBOSE=1 keeps the output of passing suites.
# ORVEX_RELEASE_TAG=vX.Y.Z is passed on to tests/test_release.lua (release check of a tag).
# The CI also runs tests/fivem/spec/report_spec.lua, outside tests/test_*.lua: give it as an
# argument to run it here (sh scripts/lua-tests.sh tests/fivem/spec/report_spec.lua).
# The image runs as the caller, on a read-only mount: no suite writes to the tree (golden and
# corpus writes are opt-in tools run outside this script), and a pulled image cannot touch .git.
set -eu
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
IMAGE=$(sh "$ROOT/driver/tests/docker/tool-image.sh" lua)
exec docker run --rm --user "$(id -u):$(id -g)" -e ORVEX_LUA_VERBOSE="${ORVEX_LUA_VERBOSE:-}" \
  -e ORVEX_RELEASE_TAG="${ORVEX_RELEASE_TAG:-}" \
  -v "$ROOT":/app:ro -w /app "$IMAGE" sh -c '
  [ $# -gt 0 ] || set -- tests/test_*.lua
  failed=0
  for suite in "$@"; do
    if [ -n "$ORVEX_LUA_VERBOSE" ] || [ $# -eq 1 ]; then
      lua "$suite" || { echo "FAIL $suite"; failed=1; }
    else
      lua "$suite" >/dev/null 2>&1 || { echo "FAIL $suite"; failed=1; }
    fi
  done
  exit $failed' sh "$@"
