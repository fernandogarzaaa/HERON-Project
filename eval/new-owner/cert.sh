#!/usr/bin/env bash
# A throwaway certificate for the stand-in, made on the spot and gone with the machine.
#   cert.sh DIR HOST...      writes DIR/ca.pem, DIR/cert.pem and DIR/key.pem
set -euo pipefail
dir=$1; shift
cd "$dir"
names=$(printf 'DNS:%s,' "$@")
openssl req -x509 -newkey rsa:2048 -nodes -days 2 -keyout ca.key -out ca.pem -subj "/CN=Heron try-out" \
  -addext "basicConstraints=critical,CA:TRUE" -addext "keyUsage=critical,keyCertSign" 2>/dev/null
openssl req -newkey rsa:2048 -nodes -keyout key.pem -out leaf.csr -subj "/CN=$1" 2>/dev/null
printf 'subjectAltName=%s\nextendedKeyUsage=serverAuth\nbasicConstraints=CA:FALSE\n' "${names%,}" > leaf.ext
openssl x509 -req -in leaf.csr -CA ca.pem -CAkey ca.key -CAcreateserial -days 2 -extfile leaf.ext -out cert.pem 2>/dev/null
rm -f ca.key leaf.csr leaf.ext
