#!/usr/bin/env bash
# Creates the ONE self-signed code-signing certificate every Heron Mac build is signed with, so the
# Keychain and privacy (TCC) grants survive updates. See docs/self-signed-signing.md.
#
#   packaging/macos/make-signing-cert.sh [OUT_DIR]      (default ~/Documents/heron-signing)
#
# Writes OUT_DIR/heron-signing.p12 (+ .password, .cert.pem, .p12.base64), refuses to overwrite an
# existing cert, and prints the GitHub secrets and the local import commands. It never touches a
# keychain itself. Keep OUT_DIR private: the p12 is the signing key. Losing it, or replacing it, changes
# the app's identity (one more round of prompts).
set -euo pipefail

CN=${HERON_CERT_CN:-Heron Self-Signed Code Signing}
OUT_DIR=${1:-$HOME/Documents/heron-signing}
DAYS=${HERON_CERT_DAYS:-3650}
# macOS's own LibreSSL writes a p12 that `security import` reads; OpenSSL 3 needs -legacy for that.
OPENSSL=${OPENSSL:-/usr/bin/openssl}

P12=$OUT_DIR/heron-signing.p12
for f in "$P12" "$OUT_DIR/heron-signing.password" "$OUT_DIR/heron-signing.cert.pem" "$OUT_DIR/heron-signing.p12.base64"; do
  if [ -e "$f" ]; then
    echo "Refusing to overwrite $f. A second certificate would change the app's identity." >&2
    echo "To rotate on purpose, move the old folder away first (see docs/self-signed-signing.md)." >&2
    exit 1
  fi
done

umask 077
mkdir -p "$OUT_DIR"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

cat > "$work/openssl.cnf" <<CNF
[req]
distinguished_name = dn
prompt = no
x509_extensions = ext
[dn]
CN = $CN
[ext]
basicConstraints = critical,CA:false
keyUsage = critical,digitalSignature
extendedKeyUsage = critical,codeSigning
subjectKeyIdentifier = hash
CNF

"$OPENSSL" req -x509 -newkey rsa:2048 -nodes -sha256 -days "$DAYS" \
  -keyout "$work/key.pem" -out "$work/cert.pem" -config "$work/openssl.cnf" 2>/dev/null
password=$("$OPENSSL" rand -hex 16)
"$OPENSSL" pkcs12 -export -inkey "$work/key.pem" -in "$work/cert.pem" -name "$CN" \
  -passout "pass:$password" -out "$P12"
cp "$work/cert.pem" "$OUT_DIR/heron-signing.cert.pem"
printf '%s' "$password" > "$OUT_DIR/heron-signing.password"
base64 < "$P12" | tr -d '\n' > "$OUT_DIR/heron-signing.p12.base64"
chmod 600 "$OUT_DIR"/heron-signing.*

fp=$("$OPENSSL" x509 -in "$work/cert.pem" -noout -fingerprint -sha1 | cut -d= -f2 | tr -d ':')
cat <<MSG
Created $P12  (valid $DAYS days, SHA-1 $fp)

1. GitHub repo secrets (Settings > Secrets and variables > Actions), or with the gh CLI:
     gh secret set MACOS_CERT_P12 < $OUT_DIR/heron-signing.p12.base64
     gh secret set MACOS_CERT_PASSWORD < $OUT_DIR/heron-signing.password
     gh secret set MACOS_CODESIGN_IDENTITY --body '$CN'

2. Local builds: import into your login keychain, then trust it for code signing.
     security import $P12 -k ~/Library/Keychains/login.keychain-db -P "\$(cat $OUT_DIR/heron-signing.password)" -T /usr/bin/codesign
     security add-trusted-cert -r trustRoot -p codeSign -k ~/Library/Keychains/login.keychain-db $OUT_DIR/heron-signing.cert.pem
   (add-trusted-cert asks for your login password.) Then:
     CODESIGN_IDENTITY='$CN' packaging/macos/build-app.sh --self-signed

Back up $OUT_DIR somewhere private. Do not commit it.
MSG
