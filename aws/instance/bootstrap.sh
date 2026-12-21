#!/bin/bash
# First boot: Flotilla code (the spend ledger lives there), systemd units, then the spend timer and the budget guard
# (first, so the spend cap covers the slow steps), the weights download (in the background), the route API image,
# the vLLM image, then vLLM and the API. The learner starts only with START_LEARNER=1 (terraform start_learner; off
# for the smoke test). Safe to run again (make refresh does, after a bundle change).
set -eu
. /etc/flotilla-live.env
B=/opt/flotilla-live
mkdir -p /data/traces /data/full /data/labels /data/guard /data/state /data/rl /data/requests /data/smoke /data/cache/vllm \
  /data/cache/hf /data/models
# the route API, the learner and the spend ledger run as uid 1000; /data/requests takes the learner's pause request
chown 1000:1000 /data/traces /data/full /data/labels /data/rl /data/requests /data/smoke /data/cache/hf
# FLOTILLA_REF: a commit (pinned, the default) or a branch
if [ ! -d /opt/flotilla/.git ]; then
  git clone -q https://github.com/MohamedKhalidmk/Flotilla.git /opt/flotilla
fi
git -C /opt/flotilla fetch -q origin
if git -C /opt/flotilla rev-parse -q --verify "origin/$FLOTILLA_REF" >/dev/null; then
  git -C /opt/flotilla checkout -q -B "$FLOTILLA_REF" "origin/$FLOTILLA_REF"
else
  git -C /opt/flotilla checkout -q --detach "$FLOTILLA_REF"
fi
git -C /opt/flotilla rev-parse HEAD > /data/state/flotilla_commit
chmod +x "$B"/instance/*.sh "$B"/instance/*.py
cp "$B"/instance/systemd/*.service "$B"/instance/systemd/*.timer "$B"/instance/systemd/*.path /etc/systemd/system/
systemctl daemon-reload
IDLE=flotilla-idle
if [ "${IDLE_STOP_HOURS:-8}" = 0 ]; then IDLE=""; fi    # 0: no idle stop at all (never started, not just stopped later)
systemctl enable flotilla-boot flotilla-spend.timer flotilla-guard $IDLE flotilla-spotwatch flotilla-sync.timer \
  flotilla-pause.path flotilla-weights flotilla-vllm flotilla-api
systemctl start flotilla-boot flotilla-spend.timer flotilla-guard $IDLE flotilla-spotwatch flotilla-sync.timer \
  flotilla-pause.path
systemctl start --no-block flotilla-weights
docker build -q -t flotilla-route-api "$B/instance/route_api" >/dev/null
docker pull -q "$VLLM_IMAGE" >/dev/null
systemctl start --no-block flotilla-vllm flotilla-api
if [ "${KEEP_RUNNING:-0}" = 1 ]; then      # only the budget stops the instance
  mkdir -p /data/state && touch /data/state/keep_running
fi
if [ "${IDLE_STOP_HOURS:-8}" = 0 ]; then
  systemctl disable --now flotilla-idle 2>/dev/null || true
fi
if [ "${START_LEARNER:-0}" = 1 ]; then
  systemctl enable flotilla-learner
  systemctl start --no-block flotilla-learner
else
  systemctl disable flotilla-learner 2>/dev/null || true
fi
