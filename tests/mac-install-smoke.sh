#!/usr/bin/env bash
# Runs the Mac path of scripts/install.sh on any system, with stand-ins for the Mac's own tools.
set -euo pipefail
cd "$(dirname "$0")/.."
sh -n scripts/install.sh
# A script that arrives without its end must not start anything.
[ "$(tail -n 1 scripts/install.sh)" = main ]
[ -z "$(sed '$d' scripts/install.sh | sh 2>&1)" ]

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp/bin" "$tmp/release" "$tmp/Applications" "$tmp/home"
fake() { printf '#!/bin/sh\n%s\n' "$2" > "$tmp/bin/$1"; chmod +x "$tmp/bin/$1"; }
fake uname 'echo Darwin'
# attach ... -mountpoint DIR (always last) puts the app there; detach empties it.
fake hdiutil 'case "$1" in
  attach) for dir; do :; done; [ -n "${NO_APP:-}" ] || { mkdir -p "$dir/Heron.app/Contents/MacOS"; echo new > "$dir/Heron.app/Contents/MacOS/Heron"; }; echo attach >> "$LOG" ;;
  detach) rm -rf "$2/Heron.app"; echo detach >> "$LOG" ;;
esac'
fake codesign 'exit "${BAD_SIGNATURE:-0}"'
fake spctl 'exit "${NOT_NOTARIZED:-0}"'
fake pgrep 'exit "${NOT_RUNNING:-1}"'
echo "disk image" > "$tmp/release/Heron-macos-universal.dmg"
(cd "$tmp/release" && sha256sum Heron-macos-universal.dmg > SHA256SUMS.txt)

export LOG="$tmp/log" HOME="$tmp/home" PATH="$tmp/bin:$PATH"
export HERON_DOWNLOAD_BASE="file://$tmp/release" HERON_INSTALL_DIR="$tmp/Applications"
app="$tmp/Applications/Heron.app"
run() { env "$@" sh scripts/install.sh > "$tmp/out" 2>&1; }
installed() { cat "$app/Contents/MacOS/Heron"; }
# Whatever happened: no half copies are left, and the disk image is out.
clean() {
  [ "$(ls -A "$tmp/Applications")" = Heron.app ] || { echo "left behind:"; ls -A "$tmp/Applications"; exit 1; }
  [ "$(grep -c attach "$LOG" || true)" = "$(grep -c detach "$LOG" || true)" ] || { echo "the disk image is still mounted"; exit 1; }
}
: > "$LOG"

run A=1 || { cat "$tmp/out"; exit 1; }
[ "$(installed)" = new ]; clean
[ "$(readlink "$HOME/.local/bin/heron")" = "$app/Contents/MacOS/heron-cli" ]

# Each of these must fail and keep the app that was there.
echo old > "$app/Contents/MacOS/Heron"
for problem in BAD_SIGNATURE=1 NOT_NOTARIZED=3 NO_APP=1 NOT_RUNNING=0; do
  if run "$problem"; then echo "installed in spite of $problem"; exit 1; fi
  [ "$(installed)" = old ] || { echo "$problem lost the old app"; exit 1; }
  clean
done

run A=1 || { cat "$tmp/out"; exit 1; }
[ "$(installed)" = new ]; clean
echo "Mac download installer smoke test: OK"
