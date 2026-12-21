#!/bin/bash
# Pause on the instance: no new questions (draining), wait for runs in flight (PAUSE_WAIT s at most), sync /data to S3,
# stop this instance. The disk stays. Run by flotilla-pause.service (the learner's make pause), by make pause from
# the laptop over SSH, and at the end of the smoke test.
# While /data/state/keep_running exists (make keep-running; capacity is scarce, so the instance stays up), a pause
# only syncs and returns: the idle watch (flotilla-idle) and the guard's spend cap still stop the instance.
# FORCE=1 stops it anyway (make pause from the laptop sets it).
set -u
. /etc/flotilla-live.env
rm -f /data/requests/pause
if [ -f /data/state/keep_running ] && [ "${FORCE:-0}" != 1 ]; then
  systemctl start flotilla-sync.service || true
  echo "keep_running is set: synced, instance left running (the idle watch stops it after IDLE_STOP_HOURS)"
  exit 0
fi
touch /data/state/draining
t=0
while [ "$t" -lt "${PAUSE_WAIT:-900}" ]; do
  n=$(curl -s 127.0.0.1:8000/inflight | python3 -c 'import json,sys; print(json.load(sys.stdin)["in_flight"])' 2>/dev/null || echo 0)
  [ "$n" = 0 ] && break
  sleep 10
  t=$((t + 10))
done
systemctl start flotilla-sync.service || true
aws ec2 stop-instances --region "$REGION" --instance-ids "$(cat /data/state/instance-id)" >/dev/null \
  || shutdown -h now
echo "stopping"
