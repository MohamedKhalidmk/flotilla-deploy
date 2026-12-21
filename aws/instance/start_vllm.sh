#!/bin/bash
# vLLM in Docker on the host network, port 8001, served name qwen_w4a16, flags from the GPU profile (terraform/main.tf).
set -eu
. /etc/flotilla-live.env
exec docker run --rm --name vllm --gpus all --network host --ipc host \
  -v "$MODEL_DIR":/model:ro -v /data/cache/vllm:/root/.cache \
  "$VLLM_IMAGE" --model /model --served-model-name "$SERVED_NAME" --host 127.0.0.1 --port 8001 $VLLM_ARGS
