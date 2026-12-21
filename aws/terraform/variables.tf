variable "project" {
  description = "Name prefix and the Project tag on every resource."
  type        = string
  default     = "flotilla-live"
}

variable "region" {
  description = "us-east-1 (chosen: on-demand G quota 14 vCPU, spot quota 0). Fallback: us-west-2 with use_spot = true (spot G quota 48 vCPU)."
  type        = string
  default     = "us-east-1"
}

variable "gpu_profile" {
  description = "l4 (g6.2xlarge, 1x L4 24 GB, 8 vCPU, $0.9776/h; chosen 2026-12-12 when no g6e.xlarge was free in us-east-1) or l40s (g6e.xlarge, 1x L40S 48 GB, 4 vCPU, $1.861/h). See aws/README.md."
  type        = string
  default     = "l4"
  validation {
    condition     = contains(["l4", "l40s", "l40s2x"], var.gpu_profile)
    error_message = "gpu_profile is l4, l40s or l40s2x (g6e.2xlarge)."
  }
}

variable "use_spot" {
  description = "false = on-demand (chosen; us-east-1 has no spot G quota). true = persistent spot request that stops (keeps the disk) on interruption: the fallback, with region = us-west-2."
  type        = bool
  default     = false
}

variable "availability_zone" {
  description = "Empty = let AWS pick (g6e.xlarge is offered in us-east-1a to 1d). Set one if capacity is short."
  type        = string
  default     = ""
}

variable "root_volume_gb" {
  description = "Root gp3 disk: AMI (~60 GB), vLLM image (~12 GB), weights (19.4 GB), traces."
  type        = number
  default     = 150
}

variable "ssh_public_key_path" {
  description = "Public half of the SSH key used for the port-forward (make keygen writes ~/.ssh/flotilla-aws)."
  type        = string
  default     = "~/.ssh/flotilla-aws.pub"
}

variable "ssh_allowed_cidr" {
  description = "Your IP as a /32 (make up fills it from checkip.amazonaws.com). Only SSH is open, only from here."
  type        = string
}

variable "alert_email" {
  description = "Where the budget alerts go. Set it in terraform.tfvars (gitignored), not in a committed file."
  type        = string
}

variable "credit_usd" {
  description = "The AWS credit this run may spend."
  type        = number
  default     = 197
}

variable "final_reserve_share" {
  description = "Share of the credit held back for the final benchmarks; the live run stops at credit * (1 - this)."
  type        = number
  default     = 0.15
}

variable "budget_start" {
  description = "Start of the budget period (annual, so a run over the new year stays in one period)."
  type        = string
  default     = "2026-12-01_00:00"
}

variable "hf_token_parameter" {
  description = "SSM SecureString holding the HF read token (written by make secrets through a hidden dialog)."
  type        = string
  default     = "/flotilla-live/hf_token"
}

variable "weights_repo" {
  description = "Private HF model repo with the Qwen3.8-27B W4A16 build used on Fir."
  type        = string
  default     = "mohamedkhaledmk7/qwen3.8-27b-w4a16-flotilla"
}

variable "flotilla_ref" {
  description = "Flotilla commit (public repo) the route API, the learner and the spend ledger run: rl-token-cost at 526959f (e1d5f6c plus the token cost, dual-unit logging and monitor, and --concurrency in flotilla/rl; not merged into restructure). The smoke test of 2026-12-12 ran on e1d5f6c; the route code (flotilla/core) is the same in both. A branch name also works but is not pinned."
  type        = string
  default     = "526959f2237472855c70769f7ead2b84ab5cb51b"
}

variable "vllm_image" {
  description = "vLLM OpenAI server image, pinned to the version of the Fir env (vLLM 0.32.0, docs/session/WORKING_SETUP.md)."
  type        = string
  default     = "vllm/vllm-openai:v0.32.0"
}

variable "learner_data_repo" {
  description = "Private HF dataset holding the learner's --dir (router_train_7.parquet, forced_api_<route>.jsonl, embeddings/; HF commit f0ec962). Empty = the learner does not start (everything else does)."
  type        = string
  default     = "mohamedkhaledmk7/flotilla-router-data"
}

variable "learner_data_path" {
  description = "Folder in learner_data_repo copied to /data/learner_data, embeddings/ kept as a subfolder (empty = the whole dataset)."
  type        = string
  default     = "rl"
}

variable "learner_stream_repo" {
  description = "Private HF dataset holding the learner's question stream (5,000 rows, flotilla.rl.dataset build)."
  type        = string
  default     = "mohamedkhaledmk7/flotilla-rl-stream"
}

variable "learner_stream" {
  description = "The stream file in learner_stream_repo, saved to /data/learner_data/<this name> and passed as --stream."
  type        = string
  default     = "rl_stream_5000.parquet"
}

variable "learner_window" {
  description = "Questions per learner window."
  type        = number
  default     = 100
}

variable "smoke_limit_usd" {
  description = "The guard's cap while the stage is smoke (the first stage): instance time plus disk since the first boot, boot and downloads included. The smoke test was approved up to US$5 (4.5); raised on 2026-12-12 to 12 for the smoke test plus idling until the live run (scarce capacity: the instance stays up)."
  type        = number
  default     = 12
}

variable "start_learner" {
  description = "Start the learner on boot. false for the smoke test; the live run turns it on (make learner-on) once approved."
  type        = bool
  default     = false
}

variable "idle_stop_hours" {
  description = "The idle watch stops the instance after this many hours with no runs in flight, no learner and no smoke test (0: never)."
  type        = number
  default     = 8
}

variable "learner_cost_unit" {
  description = "The learner's --cost-unit: tokens (GPU-independent; reward = correct - lam x (tokens_out + w x tokens_in) per run) or seconds (the old wall-seconds cost). The budget and the shutdown always use the uptime ledger in $."
  type        = string
  default     = "tokens"
}

variable "learner_token_w" {
  description = "The learner's --token-w: the tokens_in weight, fit on run-03 H100 wall seconds of the single-sample routes (0.178, R^2 0.924; Flotilla rl-token-cost a2d81a3)."
  type        = string
  default     = "0.18"
}

variable "learner_lam" {
  description = "The learner's --lam per token: 1.1e-05 matches the seconds policy at 3e-4 per H100 second on 90.8% of held-out step-1 picks and 97.1% of escalations (Flotilla rl-token-cost a2d81a3). The same on any GPU."
  type        = string
  default     = "1.1e-05"
}

variable "learner_concurrency" {
  description = "Questions the learner sends to the route API at once (--concurrency). 8 matches vLLM's --max-num-seqs on the L4: about 109 s per question against about 230 s one at a time (smoke test, 2026-12-12). 1 = one at a time."
  type        = number
  default     = 8
}

variable "initial_stage" {
  description = "The guard's stage on creation: smoke (cap smoke_limit_usd) or live (the unattended L40S run, cap credit minus 15%)."
  type        = string
  default     = "smoke"
}

variable "keep_running" {
  description = "Pauses on the instance (the learner's hook, the smoke test's end) only sync; the instance stays up. Only the budget stops it."
  type        = bool
  default     = false
}

variable "learner_timeout_s" {
  description = "The learner's client timeout per route run; a timeout is one failed run (reward 0), never a crash."
  type        = number
  default     = 7200
}

variable "learner_checkpoint_every" {
  description = "Checkpoint every N finished answers inside a window; a restart resumes there."
  type        = number
  default     = 25
}

variable "learner_auto_decide" {
  description = "\"rules\": the learner answers its own pauses (flotilla.rl.learner.auto_rules: only the budget stops); \"\": wait for make decide."
  type        = string
  default     = ""
}
