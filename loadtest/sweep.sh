#!/usr/bin/env bash
# The load test: more and more users, one step after the other.   API=<ip> PROM=<url> loadtest/sweep.sh "1:360 4:480 8:480"
set -euo pipefail
cd "$(dirname "$0")/.."
for s in $1; do
  U=${s%%:*} T=${s##*:} A=$(date +%s)
  loadtest/run.sh "users-$U" "$U" "$T" >/dev/null
  sleep 10; python3 loadtest/collect.py "users-$U" "$A" "$(($(date +%s) - 10))"
done
