#!/bin/sh
# driver/tests/docker/up.sh
# Generates the test certificates if needed, then starts the test databases and waits for them.
set -eu
DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
CERT="$DIR/certs/server-cert.pem"
# The databases read their certificate at start only: when gen-certs.sh renews it (missing
# DNS names, or less than 2 days left), the running containers are recreated to load it.
before=$(cksum "$CERT" 2>/dev/null || true)
"$DIR/gen-certs.sh"
recreate=""
if [ -n "$before" ] && [ "$before" != "$(cksum "$CERT")" ]; then
  echo "certificates renewed: recreating the test databases so they load them"
  recreate="--force-recreate"
fi
mkdir -p "$DIR/run/mysql84"
# mysqld runs as uid 999 in the container and creates its socket here.
# After a first run the folder belongs to the container user (already writable): ignore that.
chmod 777 "$DIR/run/mysql84" 2>/dev/null || [ -w "$DIR/run/mysql84" ]
docker compose -f "$DIR/compose.yml" up -d --wait $recreate "$@"
