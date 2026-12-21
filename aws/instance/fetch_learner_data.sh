#!/bin/bash
# The learner's inputs from private HF datasets, once, into /data/learner_data (the learner runs without the token):
#   - its --dir: folder LEARNER_DATA_PATH (rl/) of LEARNER_DATA_REPO (flotilla-router-data): router_train_7.parquet,
#     forced_api_<route>.jsonl, embeddings/ (kept as a subfolder);
#   - chain_env's other inputs, passed as paths: flotilla-pool pool_1450.parquet and forced500_ids.json,
#     flotilla-router-data router_table.parquet and regular_route_traces.parquet (the files chain_env reads by default)
#     into /data/learner_data/inputs/;
#   - the question stream: LEARNER_STREAM from LEARNER_STREAM_REPO (passed as --stream).
# The token goes from SSM to the container on stdin: never in an argument, a Docker env setting (Docker keeps those in
# its container config on disk), a file or a log.
set -eu
. /etc/flotilla-live.env
D=/data/learner_data
if [ -f "$D/.complete" ]; then exit 0; fi
if [ -z "${LEARNER_DATA_REPO:-}" ]; then
  echo "learner_data_repo is not set: the learner's --dir is not on HF yet; the learner does not start"
  exit 1
fi
mkdir -p "$D"
aws ssm get-parameter --region "$REGION" --name "$HF_TOKEN_PARAM" --with-decryption --query Parameter.Value --output text \
| docker run -i --rm -e REPO="$LEARNER_DATA_REPO" -e SUB="${LEARNER_DATA_PATH:-}" \
    -e STREAM_REPO="$LEARNER_STREAM_REPO" -e STREAM="$LEARNER_STREAM" -v "$D":/out python:3.12-slim bash -c \
  'IFS= read -r HF_TOKEN; export HF_TOKEN; pip install -q "huggingface_hub>=1.0" && python -c "
import os, shutil
from pathlib import Path
from huggingface_hub import hf_hub_download, snapshot_download
tok = os.environ[\"HF_TOKEN\"]
sub = os.environ[\"SUB\"].strip(\"/\")
p = Path(snapshot_download(os.environ[\"REPO\"], repo_type=\"dataset\", allow_patterns=[sub + \"/**\"] if sub else None,
                           local_dir=\"/tmp/dir\", token=tok))
shutil.copytree(p / sub if sub else p, \"/out\", dirs_exist_ok=True, ignore=shutil.ignore_patterns(\".cache\"))
get = lambda repo, f: hf_hub_download(\"mohamedkhaledmk7/\" + repo, f, repo_type=\"dataset\", local_dir=\"/tmp/in\", token=tok)
os.makedirs(\"/out/inputs\", exist_ok=True)
for repo, f in ((\"flotilla-pool\", \"pool_1450.parquet\"), (\"flotilla-pool\", \"forced500_ids.json\"),
                (\"flotilla-router-data\", \"router_table.parquet\"), (\"flotilla-router-data\", \"regular_route_traces.parquet\")):
    shutil.copy(get(repo, f), \"/out/inputs/\" + f)
s = hf_hub_download(os.environ[\"STREAM_REPO\"], os.environ[\"STREAM\"], repo_type=\"dataset\", local_dir=\"/tmp/stream\", token=tok)
shutil.copy(s, \"/out/\" + os.environ[\"STREAM\"])
"'
for f in "$LEARNER_STREAM" router_train_7.parquet inputs/pool_1450.parquet inputs/forced500_ids.json \
         inputs/router_table.parquet inputs/regular_route_traces.parquet; do
  test -f "$D/$f" || { echo "missing $f after the download"; exit 1; }
done
ls "$D"/embeddings/*.npy >/dev/null || { echo "missing embeddings/ after the download"; exit 1; }
chown -R 1000:1000 "$D"
touch "$D/.complete"
