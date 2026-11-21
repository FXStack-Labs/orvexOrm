#!/bin/sh
# driver/tests/docker/node22-smoke.sh
# Runs the MySQL and PostgreSQL connection code under Node 22 (FXServer's runtime) against the test
# databases: Bun bundles tests/integration/node22-smoke.ts, node:22 only executes it.
set -eu
# Exact version: a floating tag would change the runtime under the test without notice.
NODE_IMAGE=node:22.23.1-alpine
DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
DRIVER=$(CDPATH= cd -- "$DIR/../.." && pwd)
OUT=$(mktemp -d)
trap 'rm -rf "$OUT"' EXIT

cd "$DRIVER"
bun build tests/integration/node22-smoke.ts --target node --format cjs --outfile "$OUT/smoke.cjs" >/dev/null
for service in mysql80 mysql84; do
  docker compose -f "$DIR/compose.yml" exec -T "$service" mysql -uroot -porvex-root -e "FLUSH PRIVILEGES" 2>/dev/null
done
# The bundle resolves the docker folder from its own path: mount it where the source tree has it.
docker run --rm --network host --user "$(id -u):$(id -g)" \
  -v "$OUT:/smoke:ro" -v "$DIR:$DIR:ro" \
  "$NODE_IMAGE" node /smoke/smoke.cjs
