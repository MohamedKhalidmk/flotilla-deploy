#!/bin/bash
# The learner (flotilla.rl.learner live) in the route API image, CPU only (bge-small embeds the questions; the GPU is
# vLLM's). --serve: /metrics.json on 127.0.0.1:9100 and flotilla/rl/monitor.html on 127.0.0.1:8080, from the Flotilla
# checkout. --resume once a checkpoint exists (after a pause, a spot interruption or a reboot); the first start has
# none, and Learner.restore() fails without one.
# No HF token here: every private input is already in /data/learner_data (fetch_learner_data.sh) and passed as a path;
# the only download is the public bge-small encoder.
# Pause hook: make -C /opt/flotilla-live pause, which inside the container files a pause request that
# flotilla-pause.path picks up on the host (drain, sync, stop the instance).
set -eu
. /etc/flotilla-live.env
RESUME=""
if [ -f /data/rl/checkpoints/latest.joblib ]; then RESUME="--resume"; fi
# One BLAS/OpenMP thread: the heads' fits are small, and threaded BLAS called from the learner's worker threads is a
# known way to spin forever in C (the learner hung 16 h on 2026-12-13); the learner's --stall-s watchdog (3 h) dumps
# every thread's stack and exits 1 if it stalls anyway, and systemd restarts it from the checkpoint.
exec docker run --rm --name flotilla-learner --network host -e FLOTILLA_ON_INSTANCE=1 -e HF_HOME=/data/cache/hf \
  -e OMP_NUM_THREADS=1 -e OPENBLAS_NUM_THREADS=1 -e MKL_NUM_THREADS=1 -e PYTHONFAULTHANDLER=1 \
  -v /opt/flotilla:/opt/flotilla:ro -v /opt/flotilla-live/Makefile:/opt/flotilla-live/Makefile:ro -v /data:/data \
  -w /opt/flotilla flotilla-route-api \
  python -m flotilla.rl.learner live --dir /data/learner_data --stream "/data/learner_data/$LEARNER_STREAM" \
    --pool /data/learner_data/inputs/pool_1450.parquet --router-table /data/learner_data/inputs/router_table.parquet \
    --forced500 /data/learner_data/inputs/forced500_ids.json --traces /data/learner_data/inputs/regular_route_traces.parquet \
    --api http://127.0.0.1:8000 --run-dir /data/rl --window "$LEARNER_WINDOW" --concurrency "${LEARNER_CONCURRENCY:-8}" \
    --cost-unit "${LEARNER_COST_UNIT:-tokens}" --token-w "${LEARNER_TOKEN_W:-0.18}" --lam "${LEARNER_LAM:-1.1e-05}" \
    --budget-usd "$LIVE_LIMIT_USD" \
    --spend-ledger /data/rl/spend.json --usd-per-gpu-hour "$OD_USD_HOUR" --disk-gb "$ROOT_GB" --pause-cmd "make -C /opt/flotilla-live pause" \
    --timeout-s "${LEARNER_TIMEOUT_S:-7200}" --checkpoint-every "${LEARNER_CHECKPOINT_EVERY:-25}" \
    ${LEARNER_AUTO_DECIDE:+--auto-decide "$LEARNER_AUTO_DECIDE"} --serve $RESUME
