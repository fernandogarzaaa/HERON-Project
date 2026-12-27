#!/usr/bin/env bash
# Checks a Sparkle EdDSA signature against a public key the way an installed Heron will, with OpenSSL 3
# (the publish job runs this on Linux before the appcast goes out).
#
#   packaging/macos/sparkle-verify.sh ARCHIVE SIGNATURE_BASE64 PUBLIC_KEY_BASE64
#
# Sparkle signs the archive's bytes with plain Ed25519, so `openssl pkeyutl -verify -rawin` is the same check.
# A failure here means SPARKLE_ED_PRIVATE_KEY is not the private half of packaging/macos/sparkle-public-ed-key.txt
# (or the archive changed after signing); publishing would give installed copies an update they reject.
set -euo pipefail
[ "$#" -eq 3 ] || { echo "usage: sparkle-verify.sh ARCHIVE SIGNATURE PUBLIC_KEY" >&2; exit 2; }
archive=$1
signature=$2
public_key=$3

work=$(mktemp -d "${TMPDIR:-/tmp}/sparkle-verify.XXXXXX")
trap 'rm -rf "$work"' EXIT

# GNU coreutils `base64 --decode`; macOS/BSD `base64 -D`.
b64decode() {
  if printf 'Zg==' | base64 --decode >/dev/null 2>&1; then
    base64 --decode
  else
    base64 -D
  fi
}

printf '%s' "$public_key" | b64decode > "$work/pub.raw"
[ "$(wc -c < "$work/pub.raw" | tr -d ' ')" = 32 ] || { echo "the public key is not 32 bytes of base64" >&2; exit 1; }
printf '%s' "$signature" | b64decode > "$work/sig.raw"
[ "$(wc -c < "$work/sig.raw" | tr -d ' ')" = 64 ] || { echo "the signature is not 64 bytes of base64" >&2; exit 1; }

# SubjectPublicKeyInfo for Ed25519 (RFC 8410): a fixed 12-byte prefix, then the 32-byte key.
{ printf '\x30\x2a\x30\x05\x06\x03\x2b\x65\x70\x03\x21\x00'; cat "$work/pub.raw"; } > "$work/pub.der"
if openssl pkeyutl -verify -pubin -inkey "$work/pub.der" -keyform DER -rawin \
     -in "$archive" -sigfile "$work/sig.raw" >/dev/null 2>"$work/err"; then
  echo "Sparkle signature OK for $archive"
else
  cat "$work/err" >&2
  echo "The Sparkle signature of $archive does not verify with public key $public_key" >&2
  exit 1
fi
