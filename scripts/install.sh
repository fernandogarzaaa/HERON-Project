#!/usr/bin/env sh
# Heron installer for macOS and Linux. Downloads the release for your computer, checks it against
# the published checksums, and installs it for the current user.
#
#   curl -fsSL https://raw.githubusercontent.com/fernandogarzaaa/HERON-Project/v0.4.1/scripts/install.sh | sh
#
# Set HERON_VERSION to install a different release (default below). On a Mac it installs only a Heron signed by
# its developer and notarized by Apple.
set -eu
# Everything is in a function that the last line calls, so a script that arrives cut short does nothing.
main() {
VERSION="${HERON_VERSION:-v0.4.1}"
BASE="${HERON_DOWNLOAD_BASE:-https://github.com/fernandogarzaaa/HERON-Project/releases/download/$VERSION}"
TMP=$(mktemp -d)
MOUNT="" NEW="" OLD="" APP=""
cleanup() {
  # Stopped between the two renames below: put the old app back.
  if [ -n "$OLD" ] && [ -d "$OLD" ] && [ ! -e "$APP" ]; then mv "$OLD" "$APP" || true; fi
  [ -z "$NEW" ] || rm -rf "$NEW"
  # Never delete $TMP with the disk image still in it.
  [ -z "$MOUNT" ] || hdiutil detach "$MOUNT" -quiet || hdiutil detach "$MOUNT" -force -quiet || return 0
  rm -rf "$TMP"
}
trap cleanup EXIT
trap 'exit 1' HUP INT TERM

case "$(uname -s)" in
  Darwin) ASSET="Heron-macos-universal.dmg" ;;
  Linux)
    [ "$(uname -m)" = "x86_64" ] || { echo "This release supports 64-bit Intel/AMD Linux only. Build from source for $(uname -m): see the README."; exit 1; }
    ASSET="Heron-linux-x64.tar.gz" ;;
  *) echo "Unsupported system. On Windows, use scripts/install.ps1."; exit 1 ;;
esac

echo "Downloading Heron $VERSION ($ASSET)..."
curl -fL --proto-redir '=https' --progress-bar -o "$TMP/$ASSET" "$BASE/$ASSET"
curl -fsSL --proto-redir '=https' -o "$TMP/SHA256SUMS.txt" "$BASE/SHA256SUMS.txt"

echo "Checking the download..."
EXPECTED=$(grep " $ASSET\$" "$TMP/SHA256SUMS.txt" | awk '{print $1}')
if command -v sha256sum >/dev/null 2>&1; then ACTUAL=$(sha256sum "$TMP/$ASSET" | awk '{print $1}'); else ACTUAL=$(shasum -a 256 "$TMP/$ASSET" | awk '{print $1}'); fi
if [ -z "$EXPECTED" ] || [ "$EXPECTED" != "$ACTUAL" ]; then
  echo "The download does not match the published checksum, so nothing was installed."
  exit 1
fi

if [ "$(uname -s)" = "Darwin" ]; then
  DEST="${HERON_INSTALL_DIR:-/Applications}"
  [ -w "$DEST" ] || { DEST="$HOME/Applications"; mkdir -p "$DEST"; }
  APP="$DEST/Heron.app"
  # The app is Heron, its core is heron-cli: pgrep tells the two apart.
  if pgrep -f "^$APP/Contents/MacOS/Heron" >/dev/null 2>&1; then
    echo "Heron is open. Quit it, then run this again. Nothing was changed."
    exit 1
  fi
  mkdir -p "$TMP/mount"
  hdiutil attach "$TMP/$ASSET" -readonly -nobrowse -noautoopen -quiet -mountpoint "$TMP/mount"
  MOUNT="$TMP/mount"
  # Copy and check beside the old app, and replace that only once the new one is known to be good.
  NEW="$DEST/.Heron.app.new.$$"
  cp -R "$MOUNT/Heron.app" "$NEW"
  # Apple's own description of a Developer ID certificate, plus whose it must be (as packaging/macos/verify-release.sh).
  SIGNER='anchor apple generic and certificate 1[field.1.2.840.113635.100.6.2.6] exists and certificate leaf[field.1.2.840.113635.100.6.1.13] exists and certificate leaf[subject.OU] = "927D37273C" and identifier "app.heron.desktop"'
  if ! codesign --verify --deep --strict -R="$SIGNER" "$NEW" || ! spctl --assess --type execute "$NEW"; then
    echo "This Heron is not signed by its developer and notarized by Apple, so nothing was installed."
    exit 1
  fi
  if [ -e "$APP" ]; then
    OLD="$DEST/.Heron.app.old.$$"
    mv "$APP" "$OLD"
  fi
  mv "$NEW" "$APP"
  NEW=""
  [ -z "$OLD" ] || rm -rf "$OLD"
  OLD=""
  mkdir -p "$HOME/.local/bin"
  # The CLI inside the bundle is heron-cli: Heron and heron are the same path
  # on the default case-insensitive macOS filesystem, so linking to
  # Contents/MacOS/heron would resolve to the desktop executable and
  # invoking heron would launch the GUI instead of the CLI.
  ln -sf "$APP/Contents/MacOS/heron-cli" "$HOME/.local/bin/heron"
  echo "Heron is installed in $DEST. Open it from Launchpad or Spotlight."
  echo "The 'heron' command is at ~/.local/bin/heron."
else
  tar -xzf "$TMP/$ASSET" -C "$TMP"
  sh "$TMP/Heron-linux-x64/install.sh"
fi
}
main
