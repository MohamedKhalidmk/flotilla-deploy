#!/usr/bin/env bash
# The GPU instance as a plain model server for the other clouds. It is started and stopped, never recreated.
#   aws/serve/serve.sh up       start it (paid: US$1.861/h), learner off, guards on, TLS port up, wait for the model
#   aws/serve/serve.sh down     sync and stop it (the disk stays, about US$0.40 a day)
#   aws/serve/serve.sh status
set -euo pipefail
cd "$(dirname "$0")"
[ ! -f ~/.flotilla.env ] || . ~/.flotilla.env          # your own values (INSTANCE_ID=i-...), not in git
ID=${INSTANCE_ID:?the GPU instance id, i-...} KEY=${KEY:-$HOME/.ssh/flotilla-aws} CERTS=${CERTS:-$HOME/.flotilla-certs}
IDLE_HOURS=${IDLE_HOURS:-1}
# The instance's own ledger reads about US$3.5 below the bill (checked 2026-12-20), so 181.5 there is 185 billed.
LIMIT_USD=${LIMIT_USD:-181.5}
export AWS_REGION=us-east-1 AWS_PAGER=
q() { aws ec2 describe-instances --instance-ids "$ID" --query "Reservations[0].Instances[0].$1" --output text; }
run() { ssh -i "$KEY" -o StrictHostKeyChecking=accept-new -o ConnectTimeout=5 "ubuntu@$(q PublicIpAddress)" "$@"; }
case ${1:-} in
  up)
    # The zone is often out of L40S: ask again every minute for RETRY_MIN minutes. Only "no capacity" is retried.
    n=0
    until [ "$(q State.Name)" = running ] || out=$(aws ec2 start-instances --instance-ids "$ID" --query 'StartingInstances[0].CurrentState.Name' --output text 2>&1); do
      [[ $out == *InsufficientInstanceCapacity* ]] || { echo "$out"; exit 1; }
      n=$((n + 1)); [ "$n" -lt "${RETRY_MIN:-45}" ] || { echo "no L40S free after $n tries"; exit 2; }
      sleep 60
    done
    echo "started at $(date -u +%H:%M) UTC after $n refusals"
    # KEEP_ON_ERROR=1: leave it running to be fixed by hand (capacity may not come back after a stop)
    [ -n "${KEEP_ON_ERROR:-}" ] || trap 'echo "setup failed: stopping the instance"; aws ec2 stop-instances --instance-ids "$ID" >/dev/null' ERR
    aws ec2 wait instance-running --instance-ids "$ID"
    # first of all, before the model has loaded: the learner must not start spending
    for i in $(seq 60); do run 'sudo systemctl disable --now flotilla-learner' 2>/dev/null && break; sleep 3; [ "$i" -lt 60 ]; done
    run 'sudo rm -rf /opt/flotilla-live/serve && sudo install -d -o ubuntu /opt/flotilla-live/serve /opt/flotilla-live/serve/certs'
    IP=$(q PublicIpAddress)
    scp -q -i "$KEY" Caddyfile machine_metrics.py on_instance.sh ../instance/idle_watch.py "ubuntu@$IP:/opt/flotilla-live/serve/"
    for f in ca.crt:ca.crt qwen.crt:tls.crt qwen.key:tls.key; do scp -q -i "$KEY" "$CERTS/${f%%:*}" "ubuntu@$IP:/opt/flotilla-live/serve/certs/${f##*:}"; done
    run "sudo bash /opt/flotilla-live/serve/on_instance.sh $IDLE_HOURS $LIMIT_USD"
    echo "waiting for the model (3 to 15 min)"
    for i in $(seq 120); do run 'curl -sf 127.0.0.1:8001/v1/models >/dev/null' 2>/dev/null && break; sleep 10; [ "$i" -lt 120 ]; done
    trap - ERR; echo "serving at $IP:8443";;
  down)
    run 'sudo systemctl start flotilla-sync.service' || true
    aws ec2 stop-instances --instance-ids "$ID" >/dev/null; aws ec2 wait instance-stopped --instance-ids "$ID"; echo stopped;;
  status) q State.Name;;
  *) sed -n 2,6p "$0"; exit 1;;
esac
