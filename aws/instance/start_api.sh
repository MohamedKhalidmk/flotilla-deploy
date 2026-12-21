#!/bin/bash
# The route API container on the host network (reaches vLLM at 127.0.0.1:8001), port 8000, /data mounted for logs.
set -eu
. /etc/flotilla-live.env
exec docker run --rm --name flotilla-api --network host \
  -e DATA=/data -e OD_USD_HOUR="$OD_USD_HOUR" -e GPU_PROFILE="$GPU_PROFILE" -e SERVED_NAME="$SERVED_NAME" \
  -e FLOTILLA_REF="$(cat /data/state/flotilla_commit)" -e INSTANCE_TYPE="$(cat /data/state/instance-type)" \
  -v /opt/flotilla:/opt/flotilla:ro -v /opt/flotilla-live/instance/route_api:/opt/route_api:ro -v /data:/data \
  flotilla-route-api
