#!/bin/sh
# driver/tests/smoke/bundle-smoke.sh
# Runs the committed bundle under Node 22 without a database (tests/smoke/bundle-smoke.ts):
# Bun bundles the check, Node only executes it. ORVEX_SMOKE_RUNTIME=node uses the node on
# PATH (the CI runners, Linux and Windows); otherwise a node:22 container runs it.
set -eu
NODE_IMAGE=node:22.23.1-alpine@sha256:16e22a550f3863206a3f701448c45f7912c6896a62de43add43bb9c86130c3e2
DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
DRIVER=$(CDPATH= cd -- "$DIR/../.." && pwd)
BUNDLE="$DRIVER/../dist/orvex-driver.js"
OUT=$(mktemp -d)
trap 'rm -rf "$OUT"' EXIT

cd "$DRIVER"
bun build tests/smoke/bundle-smoke.ts --target node --format cjs --outfile "$OUT/bundle-smoke.cjs" >/dev/null
if [ "${ORVEX_SMOKE_RUNTIME:-docker}" = "node" ]; then
  major=$(node -p 'process.versions.node.split(".")[0]')
  [ "$major" = "22" ] || { echo "Node 22 expected, found $(node --version)"; exit 1; }
  node "$OUT/bundle-smoke.cjs" "$BUNDLE"
else
  docker run --rm --user "$(id -u):$(id -g)" \
    -v "$OUT:/smoke:ro" -v "$(dirname "$BUNDLE"):/dist:ro" \
    "$NODE_IMAGE" node /smoke/bundle-smoke.cjs /dist/orvex-driver.js
fi
