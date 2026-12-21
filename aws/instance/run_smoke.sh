#!/bin/bash
# The smoke test (not run by any make target): on the instance, as root,
#     sudo /opt/flotilla-live/instance/run_smoke.sh [--n 10] [--routes fast deep ...]
# Stops the learner so the GPU serves only the smoke questions, waits for the route API, runs smoke/smoke.py in the
# route API image (10 questions per route: tokens/s, seconds and US$ per question per route against run-03's GPU
# times), syncs the report to S3, then stops the instance (pause_self.sh; the disk stays). SMOKE_KEEP_RUNNING=1 skips
# the stop. The HF token (question texts) goes from SSM to the container on stdin: never in an argument, a Docker env
# setting (kept in Docker's container config on disk), a file or a log.
set -eu
. /etc/flotilla-live.env
systemctl stop flotilla-learner || true
/opt/flotilla-live/instance/wait_api.sh
aws ssm get-parameter --region "$REGION" --name "$HF_TOKEN_PARAM" --with-decryption --query Parameter.Value --output text \
| docker run -i --rm --network host -e CONCURRENCY="$CONCURRENCY" -e HF_HOME=/data/cache/hf \
    -v /opt/flotilla:/opt/flotilla:ro -v /opt/flotilla-live/smoke:/opt/smoke:ro -v /data:/data \
    flotilla-route-api bash -c 'IFS= read -r HF_TOKEN; export HF_TOKEN; exec python /opt/smoke/smoke.py "$@"' smoke "$@" \
  || echo "smoke test failed; stopping the instance anyway"
if [ "${SMOKE_KEEP_RUNNING:-0}" != 1 ]; then
  /opt/flotilla-live/instance/pause_self.sh
fi
