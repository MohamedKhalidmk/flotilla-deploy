#!/usr/bin/env bash
# One question through the front door, checking the server's name and our certificate.   ops/smoke.sh <ip[:port]> [cert dir]
set -euo pipefail
IP=${1%%:*} PORT=443; [[ $1 == *:* ]] && PORT=${1##*:}
D=${2:-$HOME/.flotilla-certs}; N=api.flotilla.internal
c() { curl -sf --max-time "$1" --resolve "$N:$PORT:$IP" --cacert "$D/ca.crt" --cert "$D/laptop.crt" --key "$D/laptop.key" "${@:2}"; }
c 10 "https://$N:$PORT/ready"; echo
A=$(c 300 "https://$N:$PORT/answer" -H 'Content-Type: application/json' -d '{"question": "What is 6 times 7?", "task_type": "math"}')
echo "$A"; [ "$(python3 -c 'import json,sys; print(json.loads(sys.argv[1])["answer"].strip())' "$A")" = 42 ]
