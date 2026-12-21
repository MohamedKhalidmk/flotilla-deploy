#!/bin/bash
# Weights from the private HF repo, once (they stay on the disk across pause and resume). The token goes from SSM to
# the container on stdin: never in an argument, a Docker env setting (Docker keeps those in its container config on
# disk), a file or a log.
set -eu
. /etc/flotilla-live.env
if [ -f "$MODEL_DIR/.complete" ]; then exit 0; fi
mkdir -p "$MODEL_DIR"
aws ssm get-parameter --region "$REGION" --name "$HF_TOKEN_PARAM" --with-decryption --query Parameter.Value --output text \
| docker run -i --rm -e WEIGHTS_REPO="$WEIGHTS_REPO" -v "$MODEL_DIR":/out python:3.12-slim bash -c \
  'IFS= read -r HF_TOKEN; export HF_TOKEN; pip install -q "huggingface_hub>=1.0" && python -c "import os; from huggingface_hub import snapshot_download; snapshot_download(os.environ[\"WEIGHTS_REPO\"], local_dir=\"/out\", token=os.environ[\"HF_TOKEN\"])"'
cd "$MODEL_DIR"
if [ -f SHA256SUMS ]; then sha256sum --quiet -c SHA256SUMS; fi
touch .complete
