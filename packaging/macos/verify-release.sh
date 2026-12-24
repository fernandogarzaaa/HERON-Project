#!/usr/bin/env bash
# Checks the Mac files of a release before they are published, on macOS:
#
#   packaging/macos/verify-release.sh DIR VERSION
#
# DIR holds Heron-macos-universal.dmg and Heron-macos-universal.zip. Both must hold the same Heron.app, signed
# with the owner's Developer ID and notarized by Apple. Leaves the app from the zip at DIR/Heron.app.
set -euo pipefail

TEAM_ID=927D37273C
[ "$#" -eq 2 ] || { echo "usage: verify-release.sh DIR VERSION" >&2; exit 2; }
version=$2
# Installed copies trust updates signed with this key, so a release may not bring another one.
sparkle_key=$(sed -e 's/#.*//' "$(dirname "$0")/sparkle-public-ed-key.txt" | tr -d '[:space:]')
cd "$1"

# Apple's own description of a Developer ID certificate, plus whose it must be.
signer='anchor apple generic and certificate 1[field.1.2.840.113635.100.6.2.6] exists and certificate leaf[field.1.2.840.113635.100.6.1.13] exists'
signer="$signer and certificate leaf[subject.OU] = \"$TEAM_ID\""

check_app() {
  codesign --verify --deep --strict -R="$signer and identifier \"app.heron.desktop\"" "$1"
  xcrun stapler validate "$1"
  spctl --assess --type execute --verbose=2 "$1"
  local found
  found=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$1/Contents/Info.plist")
  [ "$found" = "$version" ] || { echo "$1 is version $found, not $version" >&2; exit 1; }
  found=$(/usr/libexec/PlistBuddy -c 'Print :SUPublicEDKey' "$1/Contents/Info.plist")
  [ "$found" = "$sparkle_key" ] || { echo "$1 has another Sparkle key than sparkle-public-ed-key.txt" >&2; exit 1; }
}
code_hash() {
  codesign -dvvv "$1" 2>&1 | sed -n 's/^CDHash=//p'
}

rm -rf Heron.app
ditto -x -k Heron-macos-universal.zip .
# On its own line: inside $( ) a failed check would not stop the script.
check_app Heron.app

codesign --verify --strict -R="$signer" Heron-macos-universal.dmg
xcrun stapler validate Heron-macos-universal.dmg
spctl --assess --type open --context context:primary-signature --verbose=2 Heron-macos-universal.dmg
mount=$(mktemp -d)
trap 'hdiutil detach "$mount" >/dev/null 2>&1 || true; rmdir "$mount" 2>/dev/null || true' EXIT
hdiutil attach -readonly -nobrowse -noautoopen -mountpoint "$mount" Heron-macos-universal.dmg >/dev/null
check_app "$mount/Heron.app"

zip_hash=$(code_hash Heron.app)
dmg_hash=$(code_hash "$mount/Heron.app")
[ -n "$zip_hash" ] && [ "$zip_hash" = "$dmg_hash" ] || { echo "The DMG and the zip hold different apps" >&2; exit 1; }
echo "Heron $version is signed by team $TEAM_ID and notarized (code hash $zip_hash)"
