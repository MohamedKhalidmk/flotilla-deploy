#!/usr/bin/env bash
# The private certificate authority for the links between the clouds, and one certificate per end.
#   ops/certs.sh [dir]      default ~/.flotilla-certs (never in the repo); existing files are kept
# Servers are checked by name, not by address, so a new IP needs no new certificate:
#   qwen.flotilla.internal (AWS), api.flotilla.internal (Azure), hub.flotilla.internal (Google).
# Every server also asks for a client certificate from the same authority: azure, google, laptop.
set -euo pipefail
D=${1:-$HOME/.flotilla-certs}; umask 077; mkdir -p "$D"; cd "$D"
if [ ! -f ca.key ]; then
  openssl ecparam -name prime256v1 -genkey -noout -out ca.key
  openssl req -x509 -new -key ca.key -sha256 -days 90 -subj "/CN=flotilla private ca" -out ca.crt \
    -addext "basicConstraints=critical,CA:TRUE" -addext "keyUsage=critical,keyCertSign,cRLSign" 2>/dev/null
fi
cert() {   # name, usage, subject alternative name
  [ -f "$1.crt" ] && return
  openssl ecparam -name prime256v1 -genkey -noout -out "$1.key"
  openssl req -new -key "$1.key" -subj "/CN=$1" -out "$1.csr"
  printf 'basicConstraints=CA:FALSE\nkeyUsage=digitalSignature\nextendedKeyUsage=%s\nsubjectAltName=%s\n' "$2" "$3" > "$1.ext"
  openssl x509 -req -in "$1.csr" -CA ca.crt -CAkey ca.key -CAcreateserial -days 60 -sha256 -extfile "$1.ext" -out "$1.crt" 2>/dev/null
  rm "$1.csr" "$1.ext"; echo "made $1"
}
for s in qwen api hub; do cert "$s" serverAuth "DNS:$s.flotilla.internal"; done
for c in azure google laptop; do cert "$c" clientAuth "DNS:$c.client.flotilla.internal"; done
