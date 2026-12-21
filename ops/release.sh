#!/usr/bin/env bash
# Release a new version of the API: canary first, promote only if it works, else back to the running revision.
#   ops/release.sh <image tag> [helm --set for the new version, e.g. env.NOTE=v2]
# 1. one canary copy, no user traffic, and a real question asked to it directly
# 2. a 10% share of the traffic for CANARY_SECONDS (default 60), with no error allowed; CANARY_MIN (default 0) is how
#    many user questions it must have answered by then
# 3. the stable version updated copy by copy; the canary gets no more traffic, then goes
# Any failure: helm rollback to the revision that was running. Exit 1, users keep the old version throughout.
set -euo pipefail
cd "$(dirname "$0")/.."
TAG=$1 EXTRA=${2:-} NS=flotilla WATCH=${CANARY_SECONDS:-60} MIN=${CANARY_MIN:-0}
[[ $MIN =~ ^[0-9]+$ && $TAG =~ ^[A-Za-z0-9._-]{1,128}$ && $EXTRA =~ ^[A-Za-z0-9._=-]*$ ]] || { echo "bad tag or setting"; exit 1; }
PREV=$(helm -n $NS status flotilla -o json | python3 -c 'import json,sys; print(json.load(sys.stdin)["version"])')
step() { echo "== $(date -u +%H:%M:%S) $*"; }
# The front door stops using the canary first; then the canary finishes the questions it has. Removing it earlier cuts
# their connections: the clients see nothing for two minutes and then a 504.
drain_canary() {
  up --set canary.percent=0; kubectl -n $NS rollout status deploy/edge --timeout=5m; sleep 25
  local n i
  for i in $(seq 360); do
    n=$(kubectl -n $NS exec deploy/flotilla-canary -c flotilla -- python -c 'import urllib.request as u; print(next(l.split()[1].split(".")[0] for l in u.urlopen("http://127.0.0.1:8000/metrics").read().decode().splitlines() if l.startswith("flotilla_in_flight ")))' 2>/dev/null) || n=0
    [ "${n:-0}" = 0 ] && return 0
    [ $((i % 6)) = 1 ] && step "the canary still has $n questions to finish"
    sleep 5
  done
}
up() { helm -n $NS upgrade flotilla helm/flotilla --reset-then-reuse-values "$@" >/dev/null; }
back() {
  trap - EXIT INT TERM; set +e; step "FAILED: rolling back to revision $PREV"
  drain_canary
  if helm -n $NS rollback flotilla "$PREV" >/dev/null && kubectl -n $NS rollout status deploy/flotilla deploy/edge --timeout=5m
  then step "rolled back"; else step "THE ROLLBACK FAILED: look at helm history flotilla"; fi
  exit 1
}
trap back EXIT INT TERM   # however the script stops before its last line, it goes back
inside() { kubectl -n $NS exec deploy/flotilla-canary -c flotilla -- python -c "$1"; }
step "running revision $PREV; canary with $TAG $EXTRA, no traffic yet"
up --set canary.enabled=true --set canary.percent=0 --set-string canary.tag="$TAG" ${EXTRA:+--set-string "canary.$EXTRA"}
kubectl -n $NS rollout status deploy/flotilla-canary --timeout=5m
inside 'import json,urllib.request as u; r=json.load(u.urlopen(u.Request("http://127.0.0.1:8000/answer", b"{\"question\": \"What is 6 times 7?\", \"task_type\": \"math\"}", {"Content-Type": "application/json"}), timeout=300)); print("canary says", r["answer"]); assert r["answer"].strip() == "42"'
step "canary takes 10% for $WATCH s"
up --set canary.percent=10
kubectl -n $NS rollout status deploy/edge --timeout=5m
sleep "$WATCH"
inside 'import re,urllib.request as u; t=u.urlopen("http://127.0.0.1:8000/metrics").read().decode(); n={m[0]: float(m[1]) for m in re.findall(r"flotilla_requests_total\{path=\"/answer\",status=\"(\d+)\"\} (\S+)", t)}; print("canary answers by status", n); assert not any(v for k, v in n.items() if k >= "500"); u=int(n.get("200", 0)) - 1; print("user questions answered by the canary:", u); assert u >= '"$MIN"
step "promoting"
up --set-string flotilla.tag="$TAG" ${EXTRA:+--set-string "flotilla.$EXTRA"}
kubectl -n $NS rollout status deploy/flotilla --timeout=10m
drain_canary
up --set canary.enabled=false
trap - EXIT INT TERM
step "done: $TAG is stable"
