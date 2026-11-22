#!/bin/sh
# driver/tests/docker/tool-image.sh <service>
# Prints the image of a toolchain service of compose.yml (profile "tools": lua, node22, bun).
# compose.yml is the single place these images are pinned, by version and digest, so
# Dependabot (docker-compose ecosystem) proposes their updates; the scripts read them here.
set -eu
DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
service=${1:?usage: tool-image.sh <service>}
image=$(awk -v want="  $service:" '
  $0 == want { inside = 1; next }
  inside && /^  [^ ]/ { exit }
  inside && $1 == "image:" { print $2; exit }
' "$DIR/compose.yml")
[ -n "$image" ] || { echo "no image for service $service in $DIR/compose.yml" >&2; exit 1; }
printf '%s\n' "$image"
