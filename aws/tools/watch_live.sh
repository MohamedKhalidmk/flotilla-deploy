#!/bin/bash
# Watches the unattended live run from the laptop and exits at the next milestone, printing it: the first window,
# a new learner decision (stage change, auto decision), 50% or 90% of the budget, the run finished, a learner
# restart or failure, no answer or checkpoint for 2.5 h, the instance not running, or the instance unreachable for 10 checks. STATE keeps what was
# already reported, so running it again waits for the next one.
#     STATE=watch.state tools/watch_live.sh <ip> <instance id> [region]
set -u
ip=$1 id=$2 region=${3:-us-east-1}
STATE=${STATE:-$HOME/.flotilla-watch.state}
LIMIT=167.45
K=$HOME/.ssh/flotilla-aws
touch "$STATE"
get() { grep "^$1=" "$STATE" | tail -1 | cut -d= -f2-; }
put() { grep -v "^$1=" "$STATE" > "$STATE.tmp" || true; echo "$1=$2" >> "$STATE.tmp"; mv "$STATE.tmp" "$STATE"; }
miss=0
while true; do
  st=$(aws --region "$region" ec2 describe-instances --instance-ids "$id" \
    --query 'Reservations[0].Instances[0].State.Name' --output text 2>/dev/null)
  if [ -n "$st" ] && [ "$st" != running ]; then echo "MILESTONE instance $st"; exit 0; fi
  s=$(ssh -i "$K" -o ConnectTimeout=10 ubuntu@"$ip" 'echo "w=$(wc -l < /data/rl/metrics.jsonl 2>/dev/null || echo 0)" \
    "d=$(wc -l < /data/rl/decisions.jsonl 2>/dev/null || echo 0)" \
    "a=$(systemctl is-active flotilla-learner)" "r=$(systemctl show flotilla-learner -p NRestarts --value)" \
    "age=$(( $(date +%s) - $(stat -c %Y /data/rl/runs.jsonl /data/rl/checkpoints/latest.joblib 2>/dev/null | sort -n | tail -1) ))" \
    "usd=$(python3 -c "import json;print(json.load(open(\"/data/guard/spend.json\"))[\"spent_usd\"])" 2>/dev/null)"' 2>/dev/null)
  if [ -z "$s" ]; then
    miss=$((miss + 1)); [ $miss -ge 10 ] && { echo "MILESTONE unreachable for $miss checks"; exit 0; }
    sleep 120; continue
  fi
  miss=0
  eval "$s"
  if [ "${w:-0}" -ge 1 ] && [ "$(get w)" = "" ]; then put w "$w"; echo "MILESTONE first window ($s)"; exit 0; fi
  [ -n "$(get w)" ] && put w "$w"
  pd=$(get d); pr=$(get r)
  if [ "${d:-0}" -gt "${pd:-0}" ]; then put d "$d"; echo "MILESTONE new decision ($s)"; exit 0; fi
  if [ "${r:-0}" -gt "${pr:-0}" ]; then put r "$r"; echo "MILESTONE learner restarted ($s)"; exit 0; fi
  if [ "$a" != active ] && [ "$a" != activating ]; then echo "MILESTONE learner $a ($s)"; exit 0; fi
  # no answer logged and no checkpoint for 2.5 h: stalled (a checkpoint lands every 25 answers)
  if [ "${age:-0}" -gt 9000 ]; then echo "MILESTONE no progress for $((age / 60)) min ($s)"; exit 0; fi
  for pct in 50 90; do
    lim=$(python3 -c "print($LIMIT*$pct/100)")
    if [ -z "$(get p$pct)" ] && python3 -c "import sys; sys.exit(0 if float('${usd:-0}') >= $lim else 1)"; then
      put "p$pct" 1; echo "MILESTONE ${pct}% of budget (\$${usd}) ($s)"; exit 0
    fi
  done
  sleep 120
done
