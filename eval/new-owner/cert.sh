#!/usr/bin/env bash
# A throwaway certificate for the stand-in, made on the spot and gone with the machine.
#   cert.sh DIR HOST...      writes DIR/ca.pem, DIR/cert.pem and DIR/key.pem
set -euo pipefail
PATH=/usr/bin:/bin:$PATH  # a Mac's own openssl, not a second one that was installed beside it
dir=$1; shift
mkdir -p "$dir"; cd "$dir"
names=$(printf 'DNS:%s,' "$@")
# Everything is written out, so no default of this openssl comes in between.
settings() {
  cat <<CNF
[req]
distinguished_name = name
prompt = no
x509_extensions = authority
[name]
CN = $1
[authority]
basicConstraints = critical,CA:TRUE
keyUsage = critical,keyCertSign
subjectKeyIdentifier = hash
[server]
basicConstraints = CA:FALSE
extendedKeyUsage = serverAuth
subjectAltName = ${names%,}
CNF
}
settings "Heron try-out" > ca.cnf
settings "$1" > server.cnf
openssl req -x509 -newkey rsa:2048 -nodes -days 2 -keyout ca.key -out ca.pem -config ca.cnf 2>/dev/null
openssl req -newkey rsa:2048 -nodes -keyout key.pem -out server.csr -config server.cnf 2>/dev/null
openssl x509 -req -in server.csr -CA ca.pem -CAkey ca.key -CAcreateserial -days 2 -extfile server.cnf -extensions server -out cert.pem 2>/dev/null
rm -f ca.key server.csr ca.cnf server.cnf
openssl verify -CAfile ca.pem cert.pem
