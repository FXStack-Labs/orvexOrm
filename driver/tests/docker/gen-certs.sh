#!/bin/sh
# driver/tests/docker/gen-certs.sh
# Generates a throwaway test CA and one server certificate for every test database.
# Output: driver/tests/docker/certs/ (gitignored). Never use these files outside tests.
set -eu

DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
OUT="$DIR/certs"
DAYS=30
# Certificates reused by up.sh must stay valid this long (2 days): renewed before they expire.
VALID_FOR_S=172800
# Keep in sync with the static addresses of compose.yml and tests/integration/servers.ts.
# 10.213.85.84 (second bridge of mysql84), unnamed.orvex-it.test (an alias of mysql84) and
# unnamed-pg.orvex-it.test (an alias of postgres17) are left
# out on purpose: verify-full must refuse them.
NAMES="mysql80 mysql84 mariadb104 mariadb114 mariadb114-notls postgres14 postgres17"
DNS_SAN=$(for name in $NAMES; do printf 'DNS:%s.orvex-it.test,' "$name"; done)
SAN="${DNS_SAN}DNS:localhost,IP:127.0.0.1,IP:10.213.84.80,IP:10.213.84.84,IP:10.213.84.104,IP:10.213.84.114,IP:10.213.84.115,IP:10.213.84.140,IP:10.213.84.170"

# Certificates made before the DNS names were added lack them, and expired ones fail every
# TLS test: regenerate them. The databases only read them at start: restart them after that.
RENEWED=0
if [ -f "$OUT/ca.pem" ] && [ -f "$OUT/server-cert.pem" ] && [ "${1:-}" != "--force" ]; then
  if openssl x509 -in "$OUT/server-cert.pem" -noout -text | grep -q "postgres17.orvex-it.test" &&
    openssl x509 -checkend "$VALID_FOR_S" -noout -in "$OUT/server-cert.pem" >/dev/null &&
    openssl x509 -checkend "$VALID_FOR_S" -noout -in "$OUT/ca.pem" >/dev/null; then
    echo "certs already exist in $OUT (use --force to regenerate)"
    exit 0
  fi
  RENEWED=1
fi

rm -rf "$OUT"
mkdir -p "$OUT"
cd "$OUT"

openssl req -x509 -newkey rsa:2048 -nodes -days "$DAYS" -sha256 \
  -subj "/CN=OrvexORM test CA" -keyout ca-key.pem -out ca.pem 2>/dev/null

openssl req -newkey rsa:2048 -nodes -sha256 \
  -subj "/CN=orvex-test-db" -keyout server-key.pem -out server.csr 2>/dev/null

printf 'subjectAltName=%s\nbasicConstraints=CA:FALSE\nkeyUsage=digitalSignature,keyEncipherment\nextendedKeyUsage=serverAuth\n' \
  "$SAN" > server.ext
openssl x509 -req -in server.csr -CA ca.pem -CAkey ca-key.pem -CAcreateserial -days "$DAYS" -sha256 \
  -extfile server.ext -out server-cert.pem 2>/dev/null

# A second CA that signed nothing: verify-ca with it must fail.
openssl req -x509 -newkey rsa:2048 -nodes -days "$DAYS" -sha256 \
  -subj "/CN=OrvexORM unrelated CA" -keyout other-ca-key.pem -out other-ca.pem 2>/dev/null

rm -f server.csr server.ext ca.srl
# The database containers run as uid 999: the test key must be readable by them.
chmod 644 ./*.pem
echo "test certificates written to $OUT"
if [ "$RENEWED" = 1 ]; then
  echo "certificates renewed: up.sh recreates the running test databases; after a direct call, run down.sh then up.sh"
fi
