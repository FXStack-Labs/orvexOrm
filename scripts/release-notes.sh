#!/bin/sh
# scripts/release-notes.sh VERSION [CHANGELOG]
# Writes the GitHub release notes of VERSION on stdout (ARGUS A-24): the install steps
# (FXServer requirement, `set orvex_connection_string`, `ensure orvexorm`) followed by the
# `## [VERSION]` section of the CHANGELOG, up to the next `## [` heading. release.yml calls
# it; tests/test_release.lua checks its output. Fails when the section is missing or empty.
# The version and the CHANGELOG are written as data, never expanded by the shell or by awk:
# the version must pass the tag rule of release.yml (exit 2 otherwise), and awk reads the
# heading from the environment (`awk -v` would expand backslash escapes such as \062).
set -eu

if [ $# -lt 1 ] || [ -z "$1" ]; then
  echo "usage: sh scripts/release-notes.sh VERSION [CHANGELOG]" >&2
  exit 2
fi
VERSION=$1
invalid_version() {
  echo "invalid version (expected MAJOR.MINOR.PATCH[-PRERELEASE])" >&2
  exit 2
}
# The character check also rejects a newline, which grep would read as a second line.
case $VERSION in *[!0-9A-Za-z.-]*) invalid_version ;; esac
printf '%s\n' "$VERSION" | grep -Eqx '[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z.]+)?' || invalid_version
CHANGELOG=${2:-CHANGELOG.md}
DOCS_URL="https://fxstack-labs.github.io/orvexOrm/fr/docs"

SECTION=$(HEADING="## [$VERSION]" awk '
  index($0, ENVIRON["HEADING"]) == 1 { found = 1; next }
  found && /^## \[/ { exit }
  found { print }
' "$CHANGELOG")

if [ -z "$(printf '%s' "$SECTION" | tr -d '[:space:]')" ]; then
  echo "CHANGELOG has no content under '## [$VERSION]'" >&2
  exit 1
fi

printf '## OrvexORM v%s\n\n' "$VERSION"
case "$VERSION" in
  *-*)
    printf '%s\n\n' "> Préversion : à essayer hors production. GitHub marque encore la dernière version stable comme « Latest »."
    ;;
esac
printf '### Installation\n\n'
printf '%s\n' "1. Prérequis : FXServer 12913 ou plus récent (Node 22) et une base MySQL 8.0+, MariaDB 10.4+ ou PostgreSQL 14+."
# shellcheck disable=SC2016 # the backquotes are Markdown, not a command substitution
printf '2. Télécharge `orvexorm-%s.zip` ci-dessous et extrais le dossier `orvexorm` dans `resources/`.\n' "$VERSION"
cat <<'NOTES'
3. Dans `server.cfg`, indique la base **avant** `ensure orvexorm` :

```cfg
set orvex_connection_string "mysql://user:motdepasse@127.0.0.1/fivem"   # ou postgres://...
ensure orvexorm
```

Écris la chaîne avec `set`, jamais `setr` ni `sets`, qui la rendraient publique. Une base qui n'est pas sur la machine doit accepter TLS.

NOTES
printf 'Détails : [Installation](%s/installation/). Tu viens de la 1.x ? Lis [Migrer vers la 2.0](%s/migration-2.0/).\n\n' "$DOCS_URL" "$DOCS_URL"
printf '## Changements\n'
printf '%s\n' "$SECTION"
