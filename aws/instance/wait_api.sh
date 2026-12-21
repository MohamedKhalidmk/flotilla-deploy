#!/bin/bash
# Wait up to an hour for the route API to answer /ready (vLLM loaded).
for i in $(seq 1 360); do
  curl -sf 127.0.0.1:8000/ready >/dev/null && exit 0
  sleep 10
done
echo "route API not ready after an hour"
exit 1
