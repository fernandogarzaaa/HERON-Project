#!/usr/bin/env bash
# Signs the Sparkle update archive with the private EdDSA (ed25519) key, on macOS, in the release workflow.
#
#   SPARKLE_ED_PRIVATE_KEY=... packaging/macos/sparkle-sign.sh dist/Heron-macos-universal.zip dist/Heron.app
#
# Prints `signature=...` and `public_key=...` (also appended to $GITHUB_OUTPUT in GitHub Actions). The
# public key is the one in the app's Info.plist, the key installed copies will check this archive with.
#
# With no SPARKLE_ED_PRIVATE_KEY, or an app built without a public key, it warns, prints empty values
# and exits 0: the release still publishes, only without an auto-update (docs/designs/sparkle-updater.md).
set -euo pipefail

# The Sparkle release whose sign_update is used. Keep it the release macos/HeronMac/Package.swift pins:
# SPARKLE_SPM_SHA256 is the checksum in that release's own Package.swift for this same zip.
SPARKLE_VERSION=2.10.1
SPARKLE_SPM_SHA256=4c2e48a3e50ebcc2c88a58a4c7264a1a99c3c31857ce754357afb9cdb323022a

[ "$#" -eq 2 ] || { echo "usage: sparkle-sign.sh ARCHIVE APP" >&2; exit 2; }
archive=$1
app=$2

out() {
  echo "$1"
  if [ -n "${GITHUB_OUTPUT:-}" ]; then echo "$1" >> "$GITHUB_OUTPUT"; fi
}
warn() {
  if [ -n "${GITHUB_ACTIONS:-}" ]; then echo "::warning::$1"; else echo "warning: $1" >&2; fi
}
skip() {
  warn "$1"
  out signature=
  out public_key=
  exit 0
}

[ -s "$archive" ] || { echo "$archive is missing or empty" >&2; exit 1; }
[ -f "$app/Contents/Info.plist" ] || { echo "$app/Contents/Info.plist is missing" >&2; exit 1; }
public_key=$(/usr/libexec/PlistBuddy -c 'Print :SUPublicEDKey' "$app/Contents/Info.plist" 2>/dev/null || true)

if [ -z "${SPARKLE_ED_PRIVATE_KEY:-}" ]; then
  if [ -n "$public_key" ]; then
    skip "SPARKLE_ED_PRIVATE_KEY is not set: the Mac update is not signed and the appcast is not updated, so installed copies will not be offered this release."
  fi
  skip "No Sparkle keys yet (secret SPARKLE_ED_PRIVATE_KEY, packaging/macos/sparkle-public-ed-key.txt): this release has no Mac auto-update."
fi
if [ -z "$public_key" ]; then
  skip "SPARKLE_ED_PRIVATE_KEY is set but the app was built without SUPublicEDKey (packaging/macos/sparkle-public-ed-key.txt is empty): not signing, because no installed copy could check the signature."
fi

tools=$(mktemp -d "${TMPDIR:-/tmp}/sparkle-tools.XXXXXX")
trap 'rm -rf "$tools"' EXIT
curl --fail --location --silent --show-error --retry 3 --output "$tools/sparkle.zip" \
  "https://github.com/sparkle-project/Sparkle/releases/download/$SPARKLE_VERSION/Sparkle-for-Swift-Package-Manager.zip"
got=$(shasum -a 256 "$tools/sparkle.zip" | cut -d' ' -f1)
[ "$got" = "$SPARKLE_SPM_SHA256" ] \
  || { echo "Sparkle $SPARKLE_VERSION download has SHA-256 $got, expected $SPARKLE_SPM_SHA256" >&2; exit 1; }
unzip -q "$tools/sparkle.zip" bin/sign_update -d "$tools"

# The key goes in on stdin (--ed-key-file -), never on the command line.
signature=$(printf '%s' "$SPARKLE_ED_PRIVATE_KEY" | "$tools/bin/sign_update" --ed-key-file - -p "$archive")
[ -n "$signature" ] || { echo "sign_update printed no signature" >&2; exit 1; }
printf '%s' "$SPARKLE_ED_PRIVATE_KEY" | "$tools/bin/sign_update" --verify --ed-key-file - "$archive" "$signature" >/dev/null
# The publish job checks the signature against $public_key (sparkle-verify.sh), which catches a secret
# that is not the private half of the committed public key.
out "signature=$signature"
out "public_key=$public_key"
