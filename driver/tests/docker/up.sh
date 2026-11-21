#!/bin/sh
# driver/tests/docker/up.sh
# Generates the test certificates if needed, then starts the test databases and waits for them.
set -eu
DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
"$DIR/gen-certs.sh"
mkdir -p "$DIR/run/mysql84"
# mysqld runs as uid 999 in the container and creates its socket here.
# After a first run the folder belongs to the container user (already writable): ignore that.
chmod 777 "$DIR/run/mysql84" 2>/dev/null || [ -w "$DIR/run/mysql84" ]
docker compose -f "$DIR/compose.yml" up -d --wait "$@"
