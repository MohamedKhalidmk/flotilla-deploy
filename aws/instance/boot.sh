#!/bin/bash
# Every boot: clear the draining mark (set by a spot notice, a pause or the guard) and record the instance id.
set -eu
mkdir -p /data/state
rm -f /data/state/draining
TOKEN=$(curl -sX PUT http://169.254.169.254/latest/api/token -H "X-aws-ec2-metadata-token-ttl-seconds: 60")
for k in instance-id instance-type; do
  curl -s -H "X-aws-ec2-metadata-token: $TOKEN" "http://169.254.169.254/latest/meta-data/$k" > "/data/state/$k"
done
