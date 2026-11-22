#!/bin/sh
# driver/tests/smoke/bundle-smoke.sh
# Runs the committed bundle under Node 22 without a database (tests/smoke/bundle-smoke.ts):
# Bun bundles the check, Node only executes it. ORVEX_SMOKE_RUNTIME=node uses the node on
# PATH (the CI runners, Linux and Windows); otherwise a node:22 container runs it.
set -eu
DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
DRIVER=$(CDPATH= cd -- "$DIR/../.." && pwd)
# Paths relative to $DRIVER, under the workspace and not from mktemp: Git Bash on Windows
# hands them to the native bun.exe and node.exe unchanged, with no MSYS path conversion.
OUT=.smoke
BUNDLE=../dist/orvex-driver.js

cd "$DRIVER"
rm -rf "$OUT"
trap 'rm -rf "$OUT"' EXIT
bun build tests/smoke/bundle-smoke.ts --target node --format cjs --outfile "$OUT/bundle-smoke.cjs" >/dev/null
if [ "${ORVEX_SMOKE_RUNTIME:-docker}" = "node" ]; then
  version=$(node --version)
  major=${version#v}
  major=${major%%.*}
  [ "$major" = "22" ] || { echo "Node 22 expected, found $version"; exit 1; }
  node "$OUT/bundle-smoke.cjs" "$BUNDLE"
else
  # Exact version and digest, pinned once in tests/docker/compose.yml.
  NODE_IMAGE=$(sh "$DRIVER/tests/docker/tool-image.sh" node22)
  docker run --rm --user "$(id -u):$(id -g)" \
    -v "$DRIVER/$OUT:/smoke:ro" -v "$DRIVER/../dist:/dist:ro" \
    "$NODE_IMAGE" node /smoke/bundle-smoke.cjs /dist/orvex-driver.js
fi
