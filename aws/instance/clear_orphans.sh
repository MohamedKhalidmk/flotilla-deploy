#!/bin/bash
# Before the learner (re)starts (ExecStartPre): the learner is the route API's only client, so runs still in flight
# belong to a learner that died. Restarting the API ends them, so the new learner never shares vLLM with them.
set -eu
n=$(curl -sf --max-time 5 127.0.0.1:8000/inflight | python3 -c 'import json,sys; print(json.load(sys.stdin)["in_flight"])' 2>/dev/null || echo 0)
if [ "$n" -gt 0 ]; then
  echo "route API has $n runs from a learner that is gone: restarting the API"
  systemctl restart flotilla-api
fi
