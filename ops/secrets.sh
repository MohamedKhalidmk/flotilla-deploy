#!/usr/bin/env bash
# Put one cloud's certificates into its cluster.   ops/secrets.sh azure|google [cert dir]
# azure: the API's server certificate and the azure client certificate, in namespace flotilla.
# google: the hub's server certificate (namespace hub) and the google client certificate (namespace monitoring).
set -euo pipefail
D=${2:-$HOME/.flotilla-certs}
put() {   # namespace, secret, certificate name
  kubectl create namespace "$1" --dry-run=client -o yaml | kubectl apply -f - >/dev/null
  kubectl -n "$1" create secret generic "$2" --from-file=ca.crt="$D/ca.crt" --from-file=tls.crt="$D/$3.crt" \
    --from-file=tls.key="$D/$3.key" --dry-run=client -o yaml | kubectl apply -f -
}
case ${1:-} in
  azure)  put flotilla edge-tls api; put flotilla client-tls azure;;
  google) put hub edge-tls hub; put monitoring client-tls google;;
  *) echo "azure or google"; exit 1;;
esac
