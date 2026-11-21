#!/bin/sh
# driver/tests/docker/down.sh
# Stops the test databases and drops their data.
set -eu
DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
docker compose -f "$DIR/compose.yml" down -v --remove-orphans
