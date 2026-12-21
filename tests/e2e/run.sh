#!/usr/bin/env bash
# The whole multi-cloud setup on one throwaway cluster, against the fake Qwen: same charts, certificates and scripts as
# the real one. "AWS" is the runner itself (the real Caddyfile in front of the fake), "Google" and "Azure" are namespaces.
#   tests/e2e/run.sh        needs docker, kind, helm, helmfile, kubectl
# The API is a stand-in built here from dev/fake_api: same endpoints and metrics, made-up router. The real image is
# private; with access to it, API_TAG=<tag> tests that one instead.
set -euo pipefail
cd "$(dirname "$0")/../.."
REAL=${API_TAG:-}; if [ -n "$REAL" ]; then API=ghcr.io/mohamedkhalidmk/flotilla-api TAG=$REAL; else API=fake-api TAG=e2e; fi
W=$(mktemp -d) CERTS=$W/certs; export CERTS
say() { echo; echo "### $*"; }

say "AWS side: fake Qwen on localhost, the real TLS port in front of it"
ops/certs.sh "$CERTS" >/dev/null; mkdir "$W/aws" "$W/bin"; cp "$CERTS/ca.crt" "$W/aws/"; cp "$CERTS/qwen.crt" "$W/aws/tls.crt"; cp "$CERTS/qwen.key" "$W/aws/tls.key"
docker build -q -t fake-qwen:e2e dev/fake_qwen >/dev/null
docker run -d --name fake-qwen -p 127.0.0.1:8001:8001 -e QWEN_MODEL=qwen_w4a16 -e DELAY_S=0.5 -e SLOW_S=45 fake-qwen:e2e >/dev/null
printf '#!/bin/sh\necho "91, 41000, 46068, 280.5, 61"\n' > "$W/bin/nvidia-smi"; chmod +x "$W/bin/nvidia-smi"
echo '{"budget_spent_usd": 160.5, "budget_limit_usd": 181.5}' > "$W/spend.json"
PATH="$W/bin:$PATH" SPEND_FILE="$W/spend.json" nohup python3 aws/serve/machine_metrics.py >/dev/null 2>&1 &
docker run -d --name link --network host -v "$PWD/aws/serve/Caddyfile:/etc/caddy/Caddyfile:ro" -v "$W/aws:/certs:ro" caddy:2.10.2-alpine >/dev/null

say "cluster"
kind create cluster --name e2e --wait 120s
if [ -n "$REAL" ]; then docker pull -q "$API:$TAG"; else docker build -q -t "$API:$TAG" dev/fake_api; fi
kind load docker-image "$API:$TAG" --name e2e
kubectl get sc standard -o json | python3 -c 'import json,sys; d=json.load(sys.stdin); d["metadata"]={"name":"local-path"}; print(json.dumps(d))' | kubectl apply -f -
HOST=$(docker network inspect kind -f '{{range .IPAM.Config}}{{.Gateway}} {{end}}' | tr ' ' '\n' | grep -m1 '\.')
export QWEN=$HOST:8443 HUB=hub.hub.svc:8443 ALLOWED_IPS=127.0.0.1

say "only our certificate gets in, and only to the listed paths"
Q=(curl -s -o /dev/null -w '%{http_code}' --max-time 10 --resolve qwen.flotilla.internal:8443:127.0.0.1 --cacert "$CERTS/ca.crt")
[ "$("${Q[@]}" https://qwen.flotilla.internal:8443/v1/models || true)" = 000 ]
ME=(--cert "$CERTS/laptop.crt" --key "$CERTS/laptop.key")
[ "$("${Q[@]}" "${ME[@]}" https://qwen.flotilla.internal:8443/v1/models)" = 200 ]
[ "$("${Q[@]}" "${ME[@]}" https://qwen.flotilla.internal:8443/gpu/metrics)" = 200 ]
[ "$("${Q[@]}" "${ME[@]}" https://qwen.flotilla.internal:8443/version)" = 403 ]
echo ok

say "Google side: Prometheus, Grafana, MLflow, the hub"
ops/secrets.sh google "$CERTS"
HUB_SERVICE=ClusterIP helmfile -q -f clusters/google.yaml.gotmpl apply --skip-diff-on-install
kubectl -n mlflow port-forward svc/mlflow 5000:80 >/dev/null 2>&1 & sleep 3
if [ -n "$REAL" ]; then docker run --rm -u 0 -v "$W:/w" -v "$PWD/tests/e2e:/t:ro" -e PYTHONPATH=/app "$API:$TAG" python /t/make_policy.py /w/policy.joblib
else docker run --rm -u 0 -v "$W:/w" "$API:$TAG" python -m service.app /w/policy.joblib; fi
python3 ops/register_policy.py "$W/policy.joblib" --note "made-up policy for the test"

say "Azure side: the API, its front door, the metrics agent"
ops/secrets.sh azure "$CERTS"
cat > "$W/small.yaml" <<Y
edge: {serviceType: ClusterIP}
autoscaler: {maxReplicas: 3}
flotilla: {image: "$API", tag: "$TAG", resources: {requests: {cpu: 100m, memory: 300Mi}}}
Y
cp "$W/small.yaml" clusters/e2e-values.yaml
sed 's|- azure-values.yaml|- azure-values.yaml\n      - e2e-values.yaml|' clusters/azure.yaml.gotmpl > clusters/e2e.yaml.gotmpl
helmfile -q -f clusters/e2e.yaml.gotmpl apply --skip-diff-on-install
kubectl -n flotilla get pods -o wide
kubectl -n flotilla port-forward svc/edge 9443:443 >/dev/null 2>&1 & sleep 3
ops/smoke.sh 127.0.0.1:9443 "$CERTS"

say "an API copy reaches the gateway and nothing else"
kubectl -n flotilla exec deploy/flotilla -c flotilla -- python -c '
import socket
def can(h, p):
    try: socket.create_connection((h, p), 4).close(); return True
    except OSError: return False
assert can("gateway", 8001); assert not can("1.1.1.1", 443); assert not can("hub.hub.svc", 8443); print("ok")'

# load from inside the cluster, through the front door
python3 -c 'import json; print(json.dumps([{"question": f"What is {a} times {b}?", "task_type": "math"} for a in range(2, 12) for b in range(2, 12)]))' > "$W/questions.json"
kubectl create namespace load; kubectl -n load create configmap load --from-file=load.js=loadtest/load.js --from-file=questions.json="$W/questions.json"
kubectl -n load create secret generic certs --from-file=tls.crt="$CERTS/laptop.crt" --from-file=tls.key="$CERTS/laptop.key"
load() {   # name, users, seconds: starts a load job
  IP=$(kubectl -n flotilla get svc edge -o jsonpath='{.spec.clusterIP}')
  kubectl -n load apply -f - >/dev/null <<Y
apiVersion: batch/v1
kind: Job
metadata: {name: $1}
spec:
  backoffLimit: 0
  template:
    spec:
      restartPolicy: Never
      containers:
        - name: k6
          image: grafana/k6:1.3.0
          args: [run, -q, /load/load.js]
          env: [{name: IP, value: "$IP"}, {name: USERS, value: "$2"}, {name: SECONDS, value: "$3"}]
          volumeMounts: [{name: load, mountPath: /load}, {name: certs, mountPath: /certs}]
      volumes: [{name: load, configMap: {name: load}}, {name: certs, secret: {secretName: certs}}]
Y
}
result() {   # name: waits for the job and prints its line; fails if a request failed
  kubectl -n load wait --for=condition=complete "job/$1" --timeout=15m >/dev/null || { kubectl -n load logs "job/$1" --tail=20; exit 1; }
  kubectl -n load logs "job/$1" | tee "$W/$1.log" | { grep -v '^RESULT' || true; } | tail -5
  python3 - "$W/$1.log" <<'P'
import json, sys
r = json.loads(next(l for l in open(sys.argv[1]) if l.startswith("RESULT "))[7:])
print(json.dumps(r)); assert r["asked"] > 20 and r["failed"] == 0 and r["no_answer"] == 0, "requests failed"
P
}

say "a good release under load: canary, promotion, rolling update"
load good 8 300; sleep 15
CANARY_SECONDS=75 CANARY_MIN=3 ops/release.sh "$TAG" env.NOTE=v2
kubectl -n flotilla get deploy flotilla -o jsonpath='{.spec.template.spec.containers[0].env}' | grep -q '"v2"'
result good

say "a bad release under load: it must roll itself back"
load bad 8 150; sleep 10
if CANARY_SECONDS=30 ops/release.sh "$TAG" env.QWEN_MODEL=no-such-model; then echo "a bad release went through"; exit 1; fi
kubectl -n flotilla get deploy flotilla -o jsonpath='{.spec.template.spec.containers[0].env}' | grep -q 'qwen_w4a16'
[ -z "$(kubectl -n flotilla get deploy flotilla-canary --ignore-not-found -o name)" ]
result bad

say "a killed copy under load"
load kill 8 90; sleep 15
kubectl -n flotilla delete pod --wait=false "$(kubectl -n flotilla get pods -l app=flotilla -o name | head -1 | cut -d/ -f2)"
result kill

say "every panel's metrics arrived at the hub's Prometheus"
kubectl -n monitoring port-forward svc/monitoring-kube-prometheus-prometheus 9090:9090 >/dev/null 2>&1 & sleep 3
python3 - <<'P'
import json, sys, urllib.parse, urllib.request
def q(e):
    d = json.load(urllib.request.urlopen("http://127.0.0.1:9090/api/v1/query?" + urllib.parse.urlencode({"query": e})))
    return d["data"]["result"]
skip = ("vllm:time_to_first_token", "vllm:prompt_tokens")   # the fake has no such numbers
bad = []
for p in json.load(open("monitoring/flotilla-dashboard.json"))["panels"]:
    for t in p.get("targets", []):
        if not any(s in t["expr"] for s in skip) and not q(t["expr"]):
            bad.append((p["title"], t["expr"]))
print("empty panels:", bad or "none"); sys.exit(bool(bad))
P
say "ALL PASSED"
