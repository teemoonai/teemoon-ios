#!/usr/bin/env bash
# Makes the three keys NetworkConformanceServer needs on iOS, which cannot start a process, into
# .build/apple-conformance-keys (not committed). The same keys the server makes on macOS at test
# time: P-256, CN=localhost, valid two days; a and b for localhost and 127.0.0.1, c for
# example.invalid only; PKCS#12 with the password test-only. A simulator reads the Mac's files.
#   ci/make-apple-conformance-keys.sh
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
out="$root/.build/apple-conformance-keys"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
mkdir -p "$out"
key() {
  printf '[req]\ndistinguished_name = dn\nx509_extensions = v3\nprompt = no\n[dn]\nCN = localhost\n[v3]\nsubjectAltName = %s\nbasicConstraints = CA:FALSE\nkeyUsage = critical, digitalSignature\nextendedKeyUsage = serverAuth\n' "$2" > "$work/$1.cnf"
  # A private scalar with a leading zero byte may be written short by LibreSSL (see the server's
  # comment): make the key again until its scalar is 32 bytes and starts with a non-zero byte.
  for _ in $(seq 1 16); do
    /usr/bin/openssl ecparam -name prime256v1 -genkey -noout -out "$work/$1.key.pem"
    priv="$(/usr/bin/openssl ec -in "$work/$1.key.pem" -text -noout 2>/dev/null | awk '/priv:/{f=1;next}/pub:/{f=0}f' | tr -d ' :\n')"
    [ "${#priv}" -eq 64 ] && [ "${priv:0:2}" != "00" ] && break
  done
  /usr/bin/openssl req -new -x509 -sha256 -days 2 -key "$work/$1.key.pem" -out "$work/$1.cert.pem" -config "$work/$1.cnf"
  /usr/bin/openssl pkcs12 -export -inkey "$work/$1.key.pem" -in "$work/$1.cert.pem" -out "$out/$1.p12" -passout pass:test-only -name "$1"
}
key a "DNS:localhost,IP:127.0.0.1"
key b "DNS:localhost,IP:127.0.0.1"
key c "DNS:example.invalid"
echo "keys in $out"
