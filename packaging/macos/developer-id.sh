#!/usr/bin/env bash
# Signs Heron with the owner's Apple Developer ID, on the owner's Mac. See docs/apple-signing.md.
#
#   developer-id.sh request                  make a private key and the request file to upload to Apple
#   developer-id.sh finish CERT.cer          put Apple's certificate and the key in Heron's own keychain
#   developer-id.sh build KEY.p8 ISSUER_ID   build, sign and notarize the checked-out commit into dist/
#   developer-id.sh upload                   put that build in a draft GitHub release, for the v* tag
#
# The certificate and both keys never leave this Mac. The script prints none of them. Its files are in
# $HERON_SIGNING_DIR (default ~/.heron-signing, readable only by you).
set -euo pipefail
umask 077
# An empty TMPDIR (some remote shells) makes mktemp fail; unset, it uses the system's folder.
[ -n "${TMPDIR:-}" ] || unset TMPDIR

DIR=${HERON_SIGNING_DIR:-$HOME/.heron-signing}
REPO=${HERON_SIGNING_REPO:-fernandogarzaaa/HERON-Project}
# macOS's own LibreSSL writes a p12 that `security import` reads; OpenSSL 3 needs -legacy for that.
OPENSSL=${OPENSSL:-/usr/bin/openssl}
KEY=$DIR/developer-id.key
CSR=$DIR/heron.certSigningRequest
KEYCHAIN=$DIR/heron-signing.keychain-db
KEYCHAIN_PASSWORD=$DIR/keychain.password
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
MANIFEST=macos-build.txt

die() { echo "$*" >&2; exit 1; }
usage() { sed -n '4,7s/^# *//p' "$0" >&2; exit 2; }

request() {
  mkdir -p "$DIR"
  if [ -e "$KEY" ]; then
    [ -s "$CSR" ] || die "$KEY exists without $CSR. Move the folder away to start again."
    echo "The request was already made, so it is kept."
  else
    "$OPENSSL" req -new -newkey rsa:2048 -nodes -sha256 -keyout "$KEY" -out "$CSR" \
      -subj "/CN=Heron Developer ID" 2>/dev/null
  fi
  # A browser's file picker hides ~/.heron-signing. The request holds no secret.
  local upload=$CSR
  if cp "$CSR" "$HOME/Downloads/" 2>/dev/null; then upload=$HOME/Downloads/$(basename "$CSR"); fi
  echo "Upload this file to Apple: $upload"
}

finish() {
  local cer=$1 work subject identity password
  [ -s "$cer" ] || die "$cer is missing or empty"
  [ -s "$KEY" ] || die "No private key in $DIR. Run '$0 request' first."
  [ ! -e "$KEYCHAIN" ] || die "$KEYCHAIN already exists. To replace the certificate, move it away first."
  work=$(mktemp -d)
  # shellcheck disable=SC2064
  trap "rm -rf '$work'" EXIT
  "$OPENSSL" x509 -inform DER -in "$cer" -out "$work/leaf.pem" 2>/dev/null \
    || "$OPENSSL" x509 -in "$cer" -out "$work/leaf.pem"
  subject=$("$OPENSSL" x509 -in "$work/leaf.pem" -noout -subject -nameopt multiline,utf8,-esc_msb)
  identity=$(sed -n 's/^ *commonName *= *//p' <<<"$subject")
  case "$identity" in
    "Developer ID Application: "*) ;;
    *) die "This certificate is '$identity'. Heron needs one of the type 'Developer ID Application'." ;;
  esac
  [ "$("$OPENSSL" x509 -in "$work/leaf.pem" -noout -pubkey)" = "$("$OPENSSL" rsa -in "$KEY" -pubout 2>/dev/null)" ] \
    || die "This certificate was not made from $CSR, so its private key is not here."
  "$OPENSSL" x509 -in "$work/leaf.pem" -noout -checkend 0 >/dev/null || die "This certificate has expired."
  # Apple's intermediate goes in too, so a Mac that lacks it can still build the chain.
  curl --fail --silent --show-error --location --retry 3 --output "$work/ca.cer" \
    https://www.apple.com/certificateauthority/DeveloperIDG2CA.cer
  "$OPENSSL" x509 -inform DER -in "$work/ca.cer" -out "$work/ca.pem"
  [ "$("$OPENSSL" x509 -in "$work/leaf.pem" -noout -issuer_hash)" = "$("$OPENSSL" x509 -in "$work/ca.pem" -noout -subject_hash)" ] \
    || die "This certificate comes from Apple's older 'Previous Sub-CA'. Make it again and choose 'G2 Sub-CA'."
  password=$("$OPENSSL" rand -hex 24)
  P12_PASSWORD=$password "$OPENSSL" pkcs12 -export -inkey "$KEY" -in "$work/leaf.pem" -certfile "$work/ca.pem" \
    -name "$identity" -passout env:P12_PASSWORD -out "$work/id.p12"
  # A keychain of its own, so signing never needs the login password or touches other keys.
  security create-keychain -p "$password" "$KEYCHAIN"
  printf '%s' "$password" > "$KEYCHAIN_PASSWORD"
  security set-keychain-settings -lut 21600 "$KEYCHAIN"
  security import "$work/id.p12" -P "$password" -t agg -f pkcs12 -k "$KEYCHAIN" -T /usr/bin/codesign >/dev/null
  security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$password" "$KEYCHAIN" >/dev/null
  security lock-keychain "$KEYCHAIN"
  echo "Ready to sign as: $identity"
  echo "Back up $DIR somewhere private."
}

build() {
  local p8=$1 issuer=$2 key_id identity commit version line
  [ -s "$p8" ] || die "$p8 is missing or empty"
  case "$p8" in /*) ;; *) p8=$PWD/$p8 ;; esac
  key_id=${ASC_KEY_ID:-$(basename "$p8" .p8 | sed -n 's/^AuthKey_//p')}
  [ -n "$key_id" ] || die "The file name should be AuthKey_<key ID>.p8, as Apple named it."
  [[ "$issuer" =~ ^[0-9a-fA-F]{8}(-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}$ ]] || die "That is not an issuer ID."
  [ -s "$KEYCHAIN" ] && [ -s "$KEYCHAIN_PASSWORD" ] || die "No signing keychain in $DIR. Run '$0 finish' first."
  cd "$ROOT"
  # The release is made from a commit, so a build with other files in it can't be that release.
  [ -z "$(git status --porcelain)" ] || die "There are uncommitted changes here. Build from a clean checkout."
  commit=$(git rev-parse HEAD)
  version=$(sed -n 's/^version = "\([^"]*\)"/\1/p' Cargo.toml | head -1)
  rm -f "dist/$MANIFEST"

  # First compile, with the keychain still locked and Apple's key not named. Only then open the keychain, and sign.
  # That is one layer, not a wall: a build runs as you and can read what you can read, $DIR included.
  bash packaging/macos/build-app.sh --build-only
  # The signing half runs scripts from this checkout, so it must still be the commit that was asked for.
  [ "$(git rev-parse HEAD)" = "$commit" ] && [ -z "$(git status --porcelain)" ] || die "The checkout changed during the build, so nothing was signed."

  KEYCHAINS=()
  while IFS= read -r line; do
    line=${line#*\"}; line=${line%\"*}
    if [ -n "$line" ] && [ "$line" != "$KEYCHAIN" ]; then KEYCHAINS+=("$line"); fi
  done < <(security list-keychains -d user)
  # codesign looks only in the search list. The list goes back as it was, however the build ends.
  trap 'security list-keychains -d user -s ${KEYCHAINS[@]+"${KEYCHAINS[@]}"}; security lock-keychain "$KEYCHAIN"' EXIT
  security unlock-keychain -p "$(cat "$KEYCHAIN_PASSWORD")" "$KEYCHAIN"
  security list-keychains -d user -s "$KEYCHAIN" ${KEYCHAINS[@]+"${KEYCHAINS[@]}"}
  # Name the certificate by fingerprint: a person's name can have letters that tools encode differently.
  identity=$(security find-identity -p codesigning "$KEYCHAIN" | awk '/"Developer ID Application: / { print $2; exit }')
  [ -n "$identity" ] || die "$KEYCHAIN holds no Developer ID Application certificate."

  CODESIGN_IDENTITY=$identity ASC_KEY_PATH=$p8 ASC_KEY_ID=$key_id ASC_ISSUER_ID=$issuer \
    bash packaging/macos/build-app.sh --sign --skip-build
  # The release workflow checks these against the tag and the uploaded files.
  { echo "commit $commit"; echo "version $version"
    (cd dist && shasum -a 256 Heron-macos-universal.dmg Heron-macos-universal.zip); } > "dist/$MANIFEST.part"
  mv "dist/$MANIFEST.part" "dist/$MANIFEST"
  echo "Built Heron $version from $commit. Try dist/Heron-macos-universal.dmg, then run '$0 upload'."
}

upload() {
  local commit version tag draft
  cd "$ROOT/dist" 2>/dev/null && [ -s "$MANIFEST" ] || die "Nothing to upload. Run '$0 build' first."
  command -v gh >/dev/null || die "This step needs the GitHub command line tool (gh)."
  grep -E '^[0-9a-f]{64}  ' "$MANIFEST" | shasum -a 256 -c - >/dev/null || die "The files in dist changed after the build. Build again."
  commit=$(sed -n 's/^commit //p' "$MANIFEST")
  version=$(sed -n 's/^version //p' "$MANIFEST")
  tag=v$version
  gh api "repos/$REPO/commits/$commit" --silent || die "Commit $commit is not on GitHub yet. Push it first."
  if draft=$(gh release view "$tag" --repo "$REPO" --json isDraft --jq .isDraft 2>/dev/null); then
    [ "$draft" = true ] || die "$tag is already published. Never replace a published release."
  else
    gh release create "$tag" --repo "$REPO" --draft --prerelease --target "$commit" --title "Heron $tag" \
      --notes "Waiting for the tag. The release workflow fills this in and publishes it."
  fi
  gh release upload "$tag" --repo "$REPO" --clobber Heron-macos-universal.dmg Heron-macos-universal.zip "$MANIFEST"
  echo "The Mac app is in the draft release $tag, which only people who can edit the repository see."
  echo "Pushing the tag $tag at $commit publishes it."
}

case "${1:-}" in
  request) [ "$#" -eq 1 ] || usage; request ;;
  finish) [ "$#" -eq 2 ] || usage; finish "$2" ;;
  build) [ "$#" -eq 3 ] || usage; build "$2" "$3" ;;
  upload) [ "$#" -eq 1 ] || usage; upload ;;
  *) usage ;;
esac
