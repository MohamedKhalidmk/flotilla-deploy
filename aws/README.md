# Flotilla live RL on AWS

One GPU instance in us-east-1 runs everything: vLLM serving Qwen3.8-27B W4A16 (served name `qwen_w4a16`), the
Flotilla route API for the 7 routes of `configs/route_sets/router_7.json`, the learner (`flotilla/rl`, built in the
Flotilla repo) with its metrics and monitor page, and a budget guard. Every run is logged to the instance disk and
synced to a private S3 bucket. Nothing here has been applied: no instance, spot request, bucket or budget exists yet.

## Plan

| Piece | Choice |
|---|---|
| GPU | **g6e.xlarge (1x L40S 48 GB), chosen** (the default); g6.xlarge (1x L4 24 GB) stays available through `gpu_profile` |
| Region, market | **us-east-1, on-demand**, US$1.861/h (chosen). Fallback: us-west-2 on spot (`region = "us-west-2"`, `use_spot = true`) |
| Image | Deep Learning Base OSS Nvidia Driver AMI (Ubuntu 22.04): driver, Docker, NVIDIA container toolkit |
| vLLM | `vllm/vllm-openai:v0.32.0` (the Fir env), weights from the private HF repo `qwen3.8-27b-w4a16-flotilla` (19.4 GB, SHA256SUMS checked) |
| Route API | Flotilla's own route code (`flotilla.core.system.answer` with `configs/systems/qwen_strategy_<route>.json`, the run-03 and forced-pilot path) behind FastAPI on 127.0.0.1:8000 |
| Learner | `python -m flotilla.rl.learner live --serve` from the Flotilla checkout, in the route API image on CPU; `/metrics.json` on 127.0.0.1:9100 and `flotilla/rl/monitor.html` on 127.0.0.1:8080; pause hook `make -C /opt/flotilla-live pause` |
| Logs | one row per run in `/data/traces`, full trace in `/data/full`, synced to S3 every 2 min |
| Guards | on-instance guard (stops at the limit within a minute), AWS Budget with 50/80/90% emails and a stop action, 15% held back |
| Access | SSH from your IP only; vLLM, the API, the learner and the monitor listen on localhost |

### Why the L40S and not the L4

The brief asked for an L4. It fits the 4 vCPU quota, but not the model at the Fir settings:

- The checkpoint is 19.4 GB. An L4 has 22.5 GiB usable, so about 2 GiB is left for the KV cache once vLLM's
  activations and CUDA graphs are in. At the ~60 KB per token measured on Fir (813K tokens in an H100's cache) that is
  about 30K tokens. vLLM refuses to start at `--max-model-len 131072`, and one 32,768-token Deep answer does not fit.
- The `l4` profile therefore cuts the context to 40,960 and stores the KV cache in fp8 (`--kv-cache-dtype fp8`,
  about 60K tokens): Deep and Vote keep their 32,768 output budget, but the KV cache numerics differ from Fir, and
  only 2-4 questions run at once.
- Decoding is bound by memory bandwidth: 300 GB/s on the L4 against 864 GB/s on the L40S. With the small batch the L4
  lands near 25 tokens/s in total, against roughly 200 on the L40S. Per question the L40S is about 4x cheaper even
  at 2.3x the hourly price, and 8x faster in wall time.
- g6e.xlarge is also 4 vCPU.

The `l40s` profile runs every Fir flag unchanged: `--max-model-len 131072 --gpu-memory-utilization 0.92
--max-num-seqs 256 --reasoning-parser qwen3 --enable-auto-tool-choice --tool-call-parser qwen3_coder`.

### Why on-demand in us-east-1

Quotas read in the console on 2026-12-12 (G and VT vCPUs):

| Region | On-demand | Spot |
|---|---|---|
| us-east-1 | 14 | 0 |
| us-west-2 | 12 | 48 |
| us-east-2 | 6 | 0 |

g6e.xlarge (4 vCPU) is offered in us-east-1a to 1d at US$1.861/h on-demand, the same price in all three regions.
Spot that day saved little: us-east-1 US$1.69-1.82 (no quota), us-west-2 US$1.81-1.86, us-east-2 US$1.37-1.67 (no
quota). So the run is on-demand in us-east-1: no interruptions, a fixed price, and a quota with room.

### Fallback: spot in us-west-2

Set `region = "us-west-2"` and `use_spot = true` in `terraform.tfvars` (the Makefile follows the region there). The
spot request is persistent with interruption behavior `stop`, so AWS stops the instance (it is not terminated) and
the disk keeps the weights, the traces and the learner's checkpoint. Two minutes before, `spot_watch.py` marks the API
as draining (new questions get 503, so the learner waits) and syncs `/data` to S3. When capacity returns, AWS starts
the same instance again and every service, the learner included, comes back on boot with `--resume`. What is lost:
the questions in flight at that moment. The spot price is capped at the on-demand price.

`make quota` reads us-east-1 on-demand (L-DB2E81BA) and us-west-2 spot (L-3819A6DF); `make prices` shows g6e.xlarge
spot prices in both.

## Costs

| Item | Price |
|---|---|
| g6e.xlarge on-demand, us-east-1 | **US$1.861/h** (the guard and the learner count at this rate) |
| 150 GB gp3 disk | US$0.40/day, also while paused |
| S3, SSM, Budget | under US$1 in all (the budget and its action are free: first two action-enabled budgets) |

What the credit buys (US$197): the live run may spend US$167.45 and US$29.55 is held back for the final benchmarks.
US$167.45 is **about 90 instance-hours** at US$1.861/h (a little less after the disk, US$0.40 a day).

Expected GPU seconds and cost per 1,000 questions per route on g6e.xlarge at US$1.861/h. **The cost per hour is
fixed; the seconds per question are estimates, not measurements**: tokens per question from run-03 and the
forced-route pilot on Fir, divided by an assumed L40S throughput under load (200 tokens/s decode, 6,000 prefill). The
smoke test replaces them with measured numbers.

| Route | Tokens out / in per q (Fir) | s/q (est.) | Hours per 1,000 | US$ per 1,000 |
|---|---|---|---|---|
| fast | 2,047 / 506 | 10 | 2.9 | 5.3 |
| tools | 1,969 / 5,009 | 11 | 3.0 | 5.5 |
| deep | 4,791 / 405 | 24 | 6.7 | 12.4 |
| vote | 20,373 / 1,893 | 102 | 28.4 | 52.8 |
| forced_code | 5,547 / 19,913 | 31 | 8.6 | 16.1 |
| forced_rules | 1,044 / 6,104 | 6 | 1.7 | 3.2 |
| self_check | 3,407 / 2,177 | 17 | 4.8 | 9.0 |

At an always-deep pace, 90 hours is about 13,400 questions; the 5,000-question stream would take about 33 hours
(about US$62). A mix with Vote costs more, one with Fast less. If the L40S runs at half the assumed throughput, every
figure above doubles: the stream at always-deep would then take about 67 hours (about US$124), still inside the limit.

Smoke test (10 questions x 7 routes, plus about 30 min of first boot): about 1.1 hours, about US$2.05.

## Smoke test on the L4 (measured, 2026-12-12)

No g6e.xlarge was free in us-east-1a to 1d that day, so the run moved to the L4 profile.
g6.2xlarge (1x L4 24 GB) on-demand, us-east-1d, US$0.9776/h (AWS price list). vLLM 0.32.0, Qwen3.8-27B W4A16,
context 40,960 (full 32,768-token output kept), bf16 cache, 8 sequences, cache 43,042 tokens (now 43,736 with
--kv-cache-memory 3.25e9). Flotilla e1d5f6c. 10 of the forced pilot's 153 questions, the same 10 on every route,
all 10 sent at once. US$ per 1,000 = batch seconds / 10 x 1,000 / 3,600 x 0.9776.
Tokens: cost_tokens = tokens_out + 0.18 x tokens_in per run; H100-equivalent s = 0.01783 x cost_tokens + 14.29
(run-03 fit, Flotilla rl-token-cost).

| route | batch wall s | s per q | US$ per 1,000 | tokens/s (batch) | tokens out per q | cost_tokens per q | H100-equiv s per q | run-03 H100 GPU s per q | right |
|---|---|---|---|---|---|---|---|---|---|
| fast | 358 | 35.8 | 9.71 | 38.0 | 1,360 | 1,467 | 40.4 | 2.6 | 9/10 |
| forced_rules | 252 | 25.2 | 6.85 | 29.7 | 750 | 1,758 | 45.6 | n/a | 10/10 |
| tools | 348 | 34.8 | 9.45 | 33.5 | 1,167 | 2,063 | 51.1 | 4.0 | 10/10 |
| self_check | 2,052 | 205.2 | 55.73 | 20.5 | 4,204 | 4,537 | 95.2 | n/a | 8/10 |
| deep | 984 | 98.4 | 26.72 | 28.2 | 2,778 | 2,869 | 65.4 | 7.5 | 10/10 |
| forced_code | 1,158 | 115.8 | 31.44 | 29.2 | 3,386 | 6,583 | 131.7 | n/a | 9/10 |
| vote | 2,840 | 284.0 | 77.13 | 59.5 | 16,906 | 17,364 | 323.9 | 16.4 | 10/10 |

run-03 H100 GPU s per q = gpu_seconds_job / 1,450 (about 18% high, run.json); n/a for the forced routes (not in run-03).
Long tails set the batch times: one self_check answer of 30,014 tokens and vote samples up to 76,205 tokens per
question ran alone at about 14 tokens/s at the end of their batches. No answer hit the length cap.
Spend for the whole smoke test, boot and downloads included: US$2.73 by the ledger (2.75 h); the instance stays up.

### Live-run plan on this instance

The learner answers one question at a time (`step_window` loops and waits on every `/run`), while the smoke test sent
10 at once. Starting mix: the token policy's 5-fold picks (deep 69.6%, forced_code 17.3%, vote 7.4%, forced_rules 3.1%,
fast 1.4%, tools 0.7%, self_check 0.6%) with stage 1's 25% always-deep slice, so deep is about 77% of runs.

| | 10 at once (smoke) | one at a time (learner as written, estimate) |
|---|---|---|
| seconds per question | about 109 | about 230 |
| questions per hour | about 33 | about 16 |
| US$ per hour | 0.98 | 0.98 |
| US$ per 1,000 questions | about 29.5 | about 63 |
| tokens / H100-equivalent s per question | about 4,100 / 88 | the same |
| what US$164 (live limit minus spend so far) buys | about 5,500 questions: the whole 5,000-question stream (about US$148, 6.3 days) | about 2,600 questions in about 7 days; the stream would need about US$316 |

One-at-a-time latency is estimated from the smoke tokens at the about 14 tokens/s a single stream got (vote at about
800 s, its 5 samples running together). Stage 2's escalations (about 5% to vote) add about US$4 per 1,000.

## Budget guards

1. **One spend ledger, shared**: `/data/rl/spend.json`, kept by Flotilla's `flotilla/rl/spend.py` (e1d5f6c):
   running hours x US$1.861 plus the 150 GB disk (US$0.08 per GB-month) for every day since the first tick, stopped
   days included. The `flotilla-spend` timer ticks it every 60 s from boot (`spend.sh tick`); the learner reads and
   ticks the same file (`--spend-ledger /data/rl/spend.json --usd-per-gpu-hour 1.861 --disk-gb 150`), so the
   learner's budget and the auto-shutdown agree. Both write it as uid 1000. It is mirrored to S3 every minute and
   restored from there on a new instance.
2. **Guard on the instance** (`instance/guard.py`, every 60 s): `spend.sh check --limit <limit>` (exit 3 = at or over).
   At the limit it marks the API as draining, syncs the logs and stops the instance. Limits by stage (SSM
   `/flotilla-live/stage`): `smoke`, the first stage, US$4.50 (`smoke_limit_usd`); `live` (`make stage S=live`)
   credit x 0.85 = US$167.45; `final` (`make final-benchmarks`) credit minus US$3. An unknown or unreadable stage keeps
   the last one read, starting from smoke. If the check fails 5 times in a row the guard stops the instance anyway.
   It writes `/data/guard/spend.json` (the ledger's summary with stage and limit) for `make status`. The ledger
   starts at its first tick, about a minute after boot, so the first boot's first minute or two are not counted;
   the AWS Budget counts them. On the spot fallback the ledger still counts US$1.861/h, an upper bound.
3. **AWS Budget** `flotilla-live` (annual from 2026-12-01, credits excluded so real usage shows): email at 50, 80
   and 90% of actual spend and at 100% forecast; a budget action stops the instance at 85%. AWS billing data lags up
   to a day, so this is the backstop.
4. **Pause** whenever the run waits on you: `make pause` drains, waits for runs in flight, syncs, stops. Only the
   disk bills while paused. It is also the learner's pause hook: at a stop, the end of stage 4 or its budget limit
   the learner writes `pending_decision.json` and runs `make -C /opt/flotilla-live pause` in its container, which
   files `/data/requests/pause`; `flotilla-pause.path` on the host then runs the same drain, sync and stop.
5. **One copy only**: `make up` and `make resume` refuse if any other `Project=flotilla-live` instance exists, and
   `make down` cancels the persistent spot request so it cannot start a second instance.

The ledger counts this instance and its disk only. Anything else in the account shows in the AWS Budget.

## Logging

Each `POST /run` appends one row to `/data/traces/traces-<UTC hour>.jsonl` and the full Flotilla trace (every call,
tool, verifier attempt) to `/data/full/full-<UTC hour>.jsonl`; `flotilla-sync` copies `/data` to
`s3://flotilla-live-<account>/data/<instance-id>/` every 2 minutes. Row fields:

- as `regular_route_traces.parquet`, in its order: `id, route, source, task_type, tokens_in, tokens_out, model_calls,
  calls, tool_calls, hit_length, wall_seconds, correct, correct_grader1, verifier_verdict, error_stage, samples,
  sample_latency_s, verifier_attempts`;
- the learner's signals: `self_check_rounds, self_check_failed, self_check_revised`;
- live fields: `final_answer, model, run_id, ts, step, parent_run_id` (escalation), `gpu_share_seconds` (GPU time
  split among the runs in flight, so the shares add up to the busy time), `usd_per_hour, shared_cost_usd, tokens_per_s,
  instance_type, gpu_profile, flotilla_ref` (commit), `interrupted`.

`correct` is graded by the learner (it holds the gold); it posts `POST /label {run_id, id, route, correct}` and
`make traces` joins the labels into `traces/live_route_traces.parquet`. Without gold the API fills `error_stage` only
for the stages a live run can see (`token_cap`, `format_parse_failure`, `timeout_or_oom`).

The route API answers `flotilla/rl/env.LiveEnv` as it is: `POST /run {"id", "question", "task_type", "route"}`
returns `final_answer`, `wall_seconds` and every signal it reads.

## Commands

From `aws/` (`make help` lists them all):

```bash
make check                 # aws CLI, credentials, terraform, ssh key
```
```bash
make quota                 # G vCPU quotas: us-east-1 on-demand, us-west-2 spot (read-only)
```
```bash
make prices                # g6e.xlarge spot prices, us-east-1 and us-west-2 (read-only)
```
```bash
make keygen                # ~/.ssh/flotilla-aws
```
```bash
make secrets               # HF read token into SSM through a hidden dialog (never in a file)
```
```bash
make init plan             # terraform init and plan (free)
```
```bash
make up                    # PAID: create and start; first boot about 15-25 min
```
```bash
make status                # instance, spend vs limit, services, runs in flight, AWS Budget figure
```
```bash
make pause                 # drain, sync, stop; disk kept (also the learner's pause hook on the instance)
```
```bash
make resume DECISION=next  # PAID: start again and answer the learner (next, repeat or stop); DECISION optional
```
```bash
make decide DECISION=next  # answer the learner's pending decision on a running instance
```
```bash
make down                  # delete the instance and disk; bucket, logs and budget stay
```
```bash
make monitor               # print the ssh port-forward for localhost:8080 and 9100
```
```bash
make traces                # rows from S3 into traces/live_route_traces.parquet
```
```bash
make final-benchmarks      # release the held-back 15% for the final benchmarks
```

Setup before `make up`: install the AWS CLI and sign in (credentials stay in `~/.aws`), copy
`terraform/terraform.tfvars.example` to `terraform/terraform.tfvars` (gitignored) and set `gpu_profile`,
`region`, `use_spot` and `alert_email` (the example holds the chosen values). Confirm the budget alert email AWS sends.

Learner inputs and code:
- code: Flotilla pinned at `flotilla_ref` = e1d5f6c (restructure, with `flotilla/rl/spend.py`; a branch name also works, unpinned);
- question stream: `rl_stream_5000.parquet` from the private HF dataset `mohamedkhaledmk7/flotilla-rl-stream`
  (`learner_stream_repo`, `learner_stream`);
- `--dir`: folder `rl/` of the private HF dataset `mohamedkhaledmk7/flotilla-router-data` (HF commit f0ec962:
  `router_train_7.parquet`, `forced_api_<route>.jsonl` for the three forced routes, `embeddings/`), copied to
  `/data/learner_data` with `embeddings/` as a subfolder (`learner_data_repo`, `learner_data_path`);
- chain_env's other inputs, fetched once into `/data/learner_data/inputs/` and passed as `--pool`, `--router-table`,
  `--forced500`, `--traces`: `pool_1450.parquet` and `forced500_ids.json` (flotilla-pool), `router_table.parquet` and
  `regular_route_traces.parquet` (flotilla-router-data). So the learner runs without the HF token; its only download
  is the public bge-small encoder.

Every HF download (weights, learner inputs, smoke questions) gets the token from SSM on stdin, so it is never in an
argument, a Docker env setting (Docker keeps those in its container config on disk), a file or a log.

## Learner and monitor

`flotilla-learner.service` fetches the learner's data once, waits for the route API, then runs
`python -m flotilla.rl.learner live --serve` (Flotilla e1d5f6c, with the learner's own defaults: `--ref-frac` 0.25 in
stage 1, `--lam` 3e-4, deep first from stage 2) with the live limit (US$167.45) and the shared spend ledger (`--spend-ledger /data/rl/spend.json --usd-per-gpu-hour 1.861 --disk-gb 150`). `--resume` is added once `/data/rl/checkpoints/latest.joblib`
exists: the first start has no checkpoint, and `Learner.restore()` fails without one. `--serve` puts `/metrics.json`
on 127.0.0.1:9100 and the monitor page, `flotilla/rl/monitor.html` from the Flotilla checkout, on 127.0.0.1:8080.
The page is built and tested in the Flotilla repo; this repo only runs it.

Decision flow: at a decision point the learner checkpoints, writes `/data/rl/pending_decision.json` and runs its pause
command, which stops the instance (drain, sync, stop; the instance role may stop this one instance only). `make resume
DECISION=next|repeat|stop` starts it and writes `/data/rl/decision.json`; the learner comes back with `--resume`,
sees the pending file and reads the decision. On a running instance `make decide DECISION=...` writes it alone.

The learner logs every route run to `/data/rl/runs.jsonl` (with `chains.jsonl`, `metrics.jsonl`, `decisions.jsonl`,
`spend.json` and `checkpoints/`; its per-run cost field is `serial_cost_usd`, wall time x the rate); `/data/rl` is
synced to S3 with the rest of `/data`. Its budget reads the shared ledger; the guard's stop at the limit stays the
hard one. The route API's own rows (`/data/traces`) carry `shared_cost_usd` instead: the run's share of GPU time
while other runs shared the GPU, so those add up to the instance bill.

`make monitor` prints the port-forward with the current address (it changes after every stop):

```bash
ssh -i ~/.ssh/flotilla-aws -N -L 8080:127.0.0.1:8080 -L 9100:127.0.0.1:9100 ubuntu@<public ip>
```

then open http://localhost:8080.

## Smoke test

A script only; no make target runs it. With the instance up, on the instance:

```bash
sudo /opt/flotilla-live/instance/run_smoke.sh --n 10
```

It stops the learner, sends 10 of the forced pilot's 153 questions (spread over task types) through each of the 7
routes, prints per route tokens/s, seconds and US$ per question, US$ per 1,000, and the same questions' GPU seconds and
tokens on Fir (forced pilot for fast, tools, deep and the forced routes; run-03 for vote), writes
`/data/smoke/<UTC>/report.json`, syncs it to S3 and stops the instance.

## Tests

`tests/` (13 tests, no AWS, no GPU): every route of router_7 run by Flotilla's code against a fake vLLM, the row
fields against `regular_route_traces.parquet`, the GPU-time shares, draining and labels; the guard's limits by stage,
its stop at the smoke cap, an unreadable stage, a failing check, and the real `spend.sh` and `spend.py` on a ledger
file. Needs a Flotilla checkout at e1d5f6c or later and its requirements:

```bash
FLOTILLA_DIR=../Flotilla python -m pytest -q aws/tests
```

`terraform validate` passes (AWS provider ~> 5.80). Not tested without AWS: the spot interruption path, the budget
action, the systemd units, the spend timer, the learner service, the pause hook and the downloads.

## Files

| Path | What |
|---|---|
| `terraform/` | instance, security group, key pair, IAM role, S3 bucket and bundle, SSM stage parameter, budget and its action |
| `instance/` | first-boot `bootstrap.sh`, systemd units, `start_vllm.sh`, `fetch_weights.sh`, `start_learner.sh`, `fetch_learner_data.sh`, `pause_self.sh`, `spend.sh`, `guard.py`, `spot_watch.py`, `sync.sh`, `run_smoke.sh` |
| `instance/route_api/` | the route API (`app.py`), the row builder (`trace_row.py`), the image (route API and learner) |
| `smoke/smoke.py` | the smoke test |
| `tools/traces_to_parquet.py` | S3 rows and labels into one parquet |
| `tests/` | the tests and a fake vLLM |
