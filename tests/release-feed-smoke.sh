#!/usr/bin/env bash
# The last steps of a release, with throwaway keys and a local repository in place of GitHub.
set -euo pipefail
cd "$(dirname "$0")/.."
root=$PWD
work=$(mktemp -d "${TMPDIR:-/tmp}/release-feed.XXXXXX")
trap 'rm -rf "$work"' EXIT
fail() { echo "$1" >&2; exit 1; }
feed() { bash "$root/packaging/macos/sparkle-feed.sh" "$@"; }
# GNU `base64` wraps and uses `-w0`; macOS/BSD `base64` wraps and has no `-w`. Strip newlines on both.
b64() { base64 | tr -d '\n'; }

openssl genpkey -algorithm ed25519 -out "$work/key.pem"
PUBLIC_KEY=$(openssl pkey -in "$work/key.pem" -pubout -outform DER | tail -c 32 | b64)
echo "an update" > "$work/app.zip"
SIGNATURE=$(openssl pkeyutl -sign -inkey "$work/key.pem" -rawin -in "$work/app.zip" | b64)
export PUBLIC_KEY SIGNATURE

git init -q --bare "$work/origin.git"
git init -q "$work/checkout"
cd "$work/checkout"
git remote add origin "$work/origin.git"
published() { git -C "$work/origin.git" show appcast:appcast.xml; }

# The first release, a second one, and the second once more, as after a push that failed.
for tag in v9.0.0 v9.0.1 v9.0.1; do
  feed write "$tag" "$work/app.zip" appcast.xml >/dev/null
  feed push "$tag" appcast.xml >/dev/null 2>&1
done
[ "$(published | grep -c '<item>')" = 2 ] || fail "a release is missing from the feed, or is in it twice"
published | grep -Fq "releases/download/v9.0.0/Heron-macos-universal.zip" || fail "an earlier release was lost"
[ "$(git -C "$work/origin.git" ls-tree --name-only appcast)" = appcast.xml ] || fail "the branch holds more than the feed"

# A push that is refused, and a repository that can't be reached, must not look like success.
printf '#!/bin/sh\nexit 1\n' > "$work/origin.git/hooks/pre-receive"
chmod +x "$work/origin.git/hooks/pre-receive"
! feed push v9.0.1 appcast.xml >/dev/null 2>&1 || fail "a refused push passed"
git remote set-url origin "$work/nowhere.git"
! feed write v9.0.2 "$work/app.zip" lost.xml >/dev/null 2>&1 || fail "wrote a feed without reading the one there is"
mkdir "$work/bin"
# shellcheck disable=SC2016 # the fake git script must keep these expansions
printf '#!/bin/sh\n[ "$1" != fetch ] || exit 1\nexec %s "$@"\n' "$(command -v git)" > "$work/bin/git"
chmod +x "$work/bin/git"
git remote set-url origin "$work/origin.git"
! PATH="$work/bin:$PATH" feed write v9.0.2 "$work/app.zip" lost.xml >/dev/null 2>&1 || fail "wrote a feed after a fetch that failed"
[ ! -e lost.xml ] || fail "left a feed that has lost the earlier releases"

# An update that installed copies would refuse.
echo "another file" > "$work/changed.zip"
! feed write v9.0.2 "$work/changed.zip" lost.xml >/dev/null 2>&1 || fail "accepted a wrong signature"

# Signing without the private key stops the release, and gives no signature.
mkdir -p "$work/Heron.app/Contents"
touch "$work/Heron.app/Contents/Info.plist"
sed "s|/usr/libexec/PlistBuddy|$work/plist|" "$root/packaging/macos/sparkle-sign.sh" > "$work/sign.sh"
# shellcheck disable=SC2016 # PlistBuddy stand-in prints the exported public key
printf '#!/bin/sh\necho "$PUBLIC_KEY"\n' > "$work/plist"
chmod +x "$work/plist"
! SPARKLE_ED_PRIVATE_KEY='' GITHUB_OUTPUT="$work/output" bash "$work/sign.sh" "$work/app.zip" "$work/Heron.app" 2> "$work/said" || fail "went on without the private key"
grep -Fq "SPARKLE_ED_PRIVATE_KEY is not set" "$work/said" || fail "stopped for another reason: $(cat "$work/said")"
[ ! -s "$work/output" ] || fail "gave a signature without a key"
echo "Release feed smoke test: OK"
