#!/usr/bin/env bash
# Sets up Apple signing for Heron, on the owner's Mac. See docs/apple-signing.md.
#
#   developer-id.sh request            make a private key and the request file to upload to Apple
#   developer-id.sh finish CERT.cer    turn Apple's certificate into the GitHub signing secrets
#   developer-id.sh notary KEY.p8      check the App Store Connect key and save it as GitHub secrets
#
# The private keys stay in $HERON_SIGNING_DIR (default ~/.heron-signing, readable only by you) and in the
# repository's encrypted Actions secrets. This script prints none of them.
set -euo pipefail
umask 077

DIR=${HERON_SIGNING_DIR:-$HOME/.heron-signing}
REPO=${HERON_SIGNING_REPO:-fernandogarzaaa/HERON-Project}
# macOS's own LibreSSL writes a p12 that `security import` reads; OpenSSL 3 needs -legacy for that.
OPENSSL=${OPENSSL:-/usr/bin/openssl}
KEY=$DIR/developer-id.key
CSR=$DIR/heron.certSigningRequest
P12=$DIR/developer-id.p12

die() { echo "$*" >&2; exit 1; }
usage() { sed -n '4,6s/^# *//p' "$0" >&2; exit 2; }

need_gh() {
  command -v gh >/dev/null || die "This step needs the GitHub command line tool (gh)."
  gh secret list --repo "$REPO" >/dev/null || die "gh can't manage the secrets of $REPO. Sign in with 'gh auth login' first."
}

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
  local cer=$1 work subject identity password sha1
  [ -s "$cer" ] || die "$cer is missing or empty"
  [ -s "$KEY" ] || die "No private key in $DIR. Run '$0 request' first."
  need_gh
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
  # Apple's intermediate goes in the p12, so a runner that lacks it can still build the chain.
  curl --fail --silent --show-error --location --retry 3 --output "$work/ca.cer" \
    https://www.apple.com/certificateauthority/DeveloperIDG2CA.cer
  "$OPENSSL" x509 -inform DER -in "$work/ca.cer" -out "$work/ca.pem"
  [ "$("$OPENSSL" x509 -in "$work/leaf.pem" -noout -issuer_hash)" = "$("$OPENSSL" x509 -in "$work/ca.pem" -noout -subject_hash)" ] \
    || die "This certificate comes from Apple's older 'Previous Sub-CA'. Make it again and choose 'G2 Sub-CA'."
  # Name the certificate by fingerprint: a person's name can have letters that tools encode differently.
  sha1=$("$OPENSSL" x509 -in "$work/leaf.pem" -noout -fingerprint -sha1 | cut -d= -f2 | tr -d ':')
  password=$("$OPENSSL" rand -hex 24)
  P12_PASSWORD=$password "$OPENSSL" pkcs12 -export -inkey "$KEY" -in "$work/leaf.pem" -certfile "$work/ca.pem" \
    -name "$identity" -passout env:P12_PASSWORD -out "$P12"
  printf '%s' "$password" > "$DIR/developer-id.password"
  base64 < "$P12" | tr -d '\n' | gh secret set MACOS_CERT_P12 --repo "$REPO"
  printf '%s' "$password" | gh secret set MACOS_CERT_PASSWORD --repo "$REPO"
  printf '%s' "$sha1" | gh secret set MACOS_CODESIGN_IDENTITY --repo "$REPO"
  echo "Saved the signing certificate for: $identity"
  echo "Back up $DIR somewhere private."
}

notary() {
  local p8=$1 key_id issuer
  [ -s "$p8" ] || die "$p8 is missing or empty"
  need_gh
  key_id=${ASC_KEY_ID:-$(basename "$p8" .p8 | sed -n 's/^AuthKey_//p')}
  [ -n "$key_id" ] || die "The file name should be AuthKey_<key ID>.p8, as Apple named it."
  issuer=${ASC_ISSUER_ID:-}
  if [ -z "$issuer" ]; then
    read -r -p "Issuer ID (shown above the list of keys in App Store Connect): " issuer
  fi
  [[ "$issuer" =~ ^[0-9a-fA-F]{8}(-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}$ ]] || die "That is not an issuer ID."
  xcrun notarytool history --key "$p8" --key-id "$key_id" --issuer "$issuer" >/dev/null \
    || die "Apple did not accept this key, so nothing was saved."
  base64 < "$p8" | tr -d '\n' | gh secret set ASC_KEY_P8 --repo "$REPO"
  printf '%s' "$key_id" | gh secret set ASC_KEY_ID --repo "$REPO"
  printf '%s' "$issuer" | gh secret set ASC_ISSUER_ID --repo "$REPO"
  mkdir -p "$DIR"
  [ "$p8" -ef "$DIR/$(basename "$p8")" ] || mv "$p8" "$DIR/"
  echo "Apple accepted the key. It is saved in GitHub, and the file is now in $DIR."
}

case "${1:-}" in
  request) [ "$#" -eq 1 ] || usage; request ;;
  finish) [ "$#" -eq 2 ] || usage; finish "$2" ;;
  notary) [ "$#" -eq 2 ] || usage; notary "$2" ;;
  *) usage ;;
esac
