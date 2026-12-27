#!/usr/bin/env bash
# Makes the three keys TransportConformance needs on Android, which has no keytool, into the
# androidTest assets of kotlin/android (not committed; .gitignore lists the folder). The same keys
# TestCertificate.generate makes on the JVM: P-256, CN=localhost, valid two days; a and b for
# localhost and 127.0.0.1, c for example.invalid only. Legacy PKCS#12 encryption, which every
# Android version the library supports can read.
#   ci/make-conformance-keys.sh
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
out="$root/kotlin/android/src/androidTest/assets/conformance"
keytool="${JAVA_HOME:+$JAVA_HOME/bin/}keytool"
mkdir -p "$out"
key() {
  rm -f "$out/$1.p12"
  "$keytool" -J-Dkeystore.pkcs12.legacy -genkeypair -alias "$1" -keyalg EC -groupname secp256r1 \
    -dname CN=localhost -ext "san=$2" -validity 2 -keystore "$out/$1.p12" -storetype PKCS12 \
    -storepass test-only -keypass test-only
}
key a "dns:localhost,ip:127.0.0.1"
key b "dns:localhost,ip:127.0.0.1"
key c "dns:example.invalid"
