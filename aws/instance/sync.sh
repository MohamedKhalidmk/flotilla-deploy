#!/bin/bash
# /data to S3: route API rows and full traces, labels, the guard's ledger, smoke reports, and the learner's run dir
# /data/rl (runs.jsonl, metrics.jsonl, decisions.jsonl, checkpoints/). Left out: the weights, caches and the learner's
# input data (all downloaded from HF and fetched again if lost).
set -eu
. /etc/flotilla-live.env
aws s3 sync --quiet --region "$REGION" --exclude "models/*" --exclude "cache/*" --exclude "learner_data/*" \
  --exclude "*.tmp" /data "s3://$BUCKET/data/$(cat /data/state/instance-id 2>/dev/null || echo unknown)/"
