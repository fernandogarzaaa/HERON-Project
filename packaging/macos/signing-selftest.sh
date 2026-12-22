#!/usr/bin/env bash
# Proves the self-signed identity is stable: signs two different test binaries with one throwaway
# certificate (made by make-signing-cert.sh) in a temp keychain and checks that the designated
# requirement is identical and certificate-based while the cdhashes differ. Touches no real keychain.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
work=$(mktemp -d "${TMPDIR:-/tmp}/heron-signing-selftest.XXXXXX")
kc=$work/test.keychain-db
cleanup() {
  security delete-keychain "$kc" 2>/dev/null || true
  rm -rf "$work"
}
trap cleanup EXIT

CN="Heron Selftest Signing $$"
HERON_CERT_CN=$CN bash "$here/make-signing-cert.sh" "$work/cert" >/dev/null
# Refusing to overwrite is part of the contract.
if HERON_CERT_CN=$CN bash "$here/make-signing-cert.sh" "$work/cert" >/dev/null 2>&1; then
  echo "FAIL: make-signing-cert.sh overwrote an existing cert" >&2; exit 1
fi
echo "ok: second make-signing-cert.sh run refused"

pw=$(uuidgen)
security create-keychain -p "$pw" "$kc"
security set-keychain-settings -lut 600 "$kc"
security unlock-keychain -p "$pw" "$kc"
security import "$work/cert/heron-signing.p12" -P "$(cat "$work/cert/heron-signing.password")" -A -t cert -f pkcs12 -k "$kc" -T /usr/bin/codesign >/dev/null
security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$pw" "$kc" >/dev/null
sha1=$(security find-certificate -c "$CN" -Z "$kc" | awk '/SHA-1 hash:/ {print $3}')

build() { # build N IDENTITY: a tiny Mach-O whose content depends on N, signed with the cert
  printf 'int main(void){return %s;}\n' "$1" > "$work/t$1.c"
  cc -o "$work/t$1" "$work/t$1.c"
  codesign --force --options runtime -i app.heron.selftest --sign "$2" --keychain "$kc" "$work/t$1"
  codesign --verify --strict "$work/t$1"
}
# Build 1 by SHA-1, build 2 by name: CI passes the name (MACOS_CODESIGN_IDENTITY), both must work.
build 1 "$sha1" 2>/dev/null; build 2 "$CN" 2>/dev/null

dr() { codesign -d -r- "$1" 2>&1 | sed -n 's/^designated => //p'; }
hash_of() { codesign -d --verbose=4 "$1" 2>&1 | sed -n 's/^CDHash=//p'; }
dr1=$(dr "$work/t1"); dr2=$(dr "$work/t2")
h1=$(hash_of "$work/t1"); h2=$(hash_of "$work/t2")
echo "build 1: cdhash=$h1"
echo "         DR: $dr1"
echo "build 2: cdhash=$h2"
echo "         DR: $dr2"
[ -n "$dr1" ] || { echo "FAIL: no designated requirement" >&2; exit 1; }
[ -n "$h1" ] && [ "$h1" != "$h2" ] || { echo "FAIL: cdhashes should differ" >&2; exit 1; }
[ "$dr1" = "$dr2" ] \
  || { echo "FAIL: designated requirements differ" >&2; exit 1; }
grep -q 'certificate leaf' <<<"$dr1" || { echo "FAIL: DR is not certificate-based" >&2; exit 1; }
grep -q cdhash <<<"$dr1" && { echo "FAIL: DR is cdhash-based" >&2; exit 1; }
echo "PASS: same certificate-based requirement across builds, cdhashes differ"
