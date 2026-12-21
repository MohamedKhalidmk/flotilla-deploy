#!/usr/bin/env bash
# One load run from the Google VM through the API's public door on Azure.   loadtest/run.sh <name> <users> <seconds>
# Prints one RESULT line and keeps it in loadtest/out/<name>.json. Needs KUBECONFIG for the Google cluster and API=<ip>.
set -euo pipefail
cd "$(dirname "$0")/.."
NAME=$1 USERS=$2 SECONDS_=$3 D=${CERTS:-$HOME/.flotilla-certs}; mkdir -p loadtest/out
put() { kubectl create "$@" --dry-run=client -o yaml | kubectl apply --server-side --force-conflicts -f - >/dev/null; }
put namespace load
put -n load configmap load --from-file=load.js=loadtest/load.js --from-file=questions.json="${QUESTIONS:-loadtest/questions.json}"
put -n load secret generic certs --from-file=tls.crt="$D/laptop.crt" --from-file=tls.key="$D/laptop.key"
kubectl -n load delete job "$NAME" --ignore-not-found >/dev/null
kubectl -n load apply -f - >/dev/null <<Y
apiVersion: batch/v1
kind: Job
metadata: {name: $NAME}
spec:
  backoffLimit: 0
  template:
    spec:
      restartPolicy: Never
      automountServiceAccountToken: false
      containers:
        - name: k6
          image: grafana/k6:1.3.0
          args: [run, -q, /load/load.js]
          env: [{name: IP, value: "$API"}, {name: USERS, value: "$USERS"}, {name: SECONDS, value: "$SECONDS_"}]
          volumeMounts: [{name: load, mountPath: /load}, {name: certs, mountPath: /certs}]
      volumes: [{name: load, configMap: {name: load}}, {name: certs, secret: {secretName: certs}}]
Y
[ -z "${NO_WAIT:-}" ] || exit 0
kubectl -n load wait --for=condition=complete "job/$NAME" --timeout="$((SECONDS_ + 1900))s" >/dev/null
kubectl -n load logs "job/$NAME" | tee "loadtest/out/$NAME.log" | sed -n 's/^RESULT //p' | tee "loadtest/out/$NAME.json"
