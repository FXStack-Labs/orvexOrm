#!/bin/sh
# driver/tests/docker/hostname-tls.sh
# Runs tests/hostname in a Bun container on the compose bridge: Docker's DNS resolves the
# <service>.orvex-it.test names there, so verify-full is checked against a real host name
# without editing /etc/hosts. Start the databases first (tests/docker/up.sh).
set -eu
DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
# Exact version and digest, pinned once in compose.yml (the Bun of packageManager): a moved tag
# would change the runtime under the test without notice.
BUN_IMAGE=$(sh "$DIR/tool-image.sh" bun)
NETWORK=orvex-driver-it_orvex-it
DRIVER=$(CDPATH= cd -- "$DIR/../.." && pwd)

if ! docker network inspect "$NETWORK" >/dev/null 2>&1; then
  echo "network $NETWORK not found: run tests/docker/up.sh first" >&2
  exit 1
fi
# The tests resolve the docker folder from their own path: mount the driver where the source tree has it,
# read-only (the tests only read; HOME=/tmp keeps Bun's caches out of the mount).
docker run --rm --network "$NETWORK" --user "$(id -u):$(id -g)" -e HOME=/tmp \
  -v "$DRIVER:$DRIVER:ro" -w "$DRIVER" \
  "$BUN_IMAGE" bun test tests/hostname
