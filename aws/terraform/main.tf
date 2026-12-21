locals {
  # Per GPU: instance type, on-demand price (us-east-1, checked 2026-12-12) and the vLLM flags.
  # Fir flags (configs/servers.json, qwen_w4a16): --max-model-len 131072 --gpu-memory-utilization 0.92
  # --max-num-seqs 256 --reasoning-parser qwen3 --enable-auto-tool-choice --tool-call-parser qwen3_coder.
  # l40s keeps them all. l4 (g6.2xlarge, 1x L4 24 GB, 8 vCPU, 32 GiB RAM) cannot keep 131,072: vLLM loads the 17.65 GB
  # backbone (the 1.77 GB MTP head only with speculative decoding; the vision encoder is skipped with image and video
  # limits at 0), leaving about 3-4 GiB for the cache. Only 16 of the 64 layers are full attention (4 KV heads x 256),
  # so the cache is 64 KB per token in bf16: one 32,768-token answer plus its prompt is about 2.2 GiB. So l4 cuts the
  # context to 40,960 (the full 32,768-token output budget stays) and keeps Fir's bf16 cache; 8 sequences at once
  # (vote's 5 samples run together; a longer queue waits in vLLM).
  # Measured on the first boot (2026-12-12, vLLM 0.32.0): weights 16.71 GiB, peak activation 0.42 GiB, CUDA graphs
  # 0.04 GiB, 22.04 GiB on the card. Sizing the cache by --gpu-memory-utilization 0.92 gave 2.99 GiB (43,042 tokens)
  # on one start and 0.87 GiB (refused: one 40,960-token request needs 2.82 GiB) on another, so l4 sets the cache
  # size itself: --kv-cache-memory 3,250,000,000 bytes (3.03 GiB; 3.0e9 left 2.75 GiB after the per-sequence state,
  # under the 2.82 GiB one request needs): 43,736 tokens, card at 20.7 of 23 GB. The 18 GiB checkpoint read at
  # about 15 MB/s through mmap (740 s); prefetch reads it sequentially first.
  fir_flags = "--reasoning-parser qwen3 --enable-auto-tool-choice --tool-call-parser qwen3_coder"
  profiles = {
    l4 = {
      instance_type = "g6.2xlarge"
      od_usd_hour   = 0.9776
      vllm_args     = "--max-model-len 40960 --kv-cache-memory 3250000000 --max-num-seqs 8 --limit-mm-per-prompt.image 0 --limit-mm-per-prompt.video 0 --safetensors-load-strategy=prefetch ${local.fir_flags}"
      concurrency   = 10
    }
    # l40s (2026-12-12, after the L4's first live window: one 30,000-token answer filled 70% of its 43,736-token
    # cache, so 8 at once ran 2 at a time): Fir's 131,072 context (the full 32,768-token output), the cache set
    # explicitly to 24e9 bytes (22.4 GiB: about 366,000 tokens, 8 full-length answers at once) beside the 16.71 GiB of
    # weights, about 41.5 of the card's 44.4 GiB; vision encoder skipped as on the L4.
    l40s = {
      instance_type = "g6e.xlarge"
      od_usd_hour   = 1.861
      vllm_args     = "--max-model-len 131072 --kv-cache-memory 24000000000 --max-num-seqs 256 --limit-mm-per-prompt.image 0 --limit-mm-per-prompt.video 0 --safetensors-load-strategy=prefetch ${local.fir_flags}"
      concurrency   = 32
    }
    # the same L40S with 8 vCPU and 64 GiB RAM (g6e.2xlarge), only when g6e.xlarge has no capacity
    l40s2x = {
      instance_type = "g6e.2xlarge"
      od_usd_hour   = 2.24208
      vllm_args     = "--max-model-len 131072 --kv-cache-memory 24000000000 --max-num-seqs 256 --limit-mm-per-prompt.image 0 --limit-mm-per-prompt.video 0 --safetensors-load-strategy=prefetch ${local.fir_flags}"
      concurrency   = 32
    }
  }
  p              = local.profiles[var.gpu_profile]
  live_limit_usd = floor(var.credit_usd * (1 - var.final_reserve_share) * 100) / 100
  bucket         = "${var.project}-${data.aws_caller_identity.me.account_id}"
}

data "aws_caller_identity" "me" {}

# Deep Learning Base OSS Nvidia Driver AMI, Ubuntu 22.04: NVIDIA driver, Docker and the NVIDIA container toolkit.
data "aws_ssm_parameter" "dlami" {
  name = "/aws/service/deeplearning/ami/x86_64/base-oss-nvidia-driver-gpu-ubuntu-22.04/latest/ami-id"
}

data "aws_vpc" "default" {
  default = true
}

resource "aws_key_pair" "me" {
  key_name   = var.project
  public_key = file(pathexpand(var.ssh_public_key_path))
}

resource "aws_security_group" "gpu" {
  name        = var.project
  description = "SSH from one address; the API, vLLM, the learner and the monitor stay on localhost"
  vpc_id      = data.aws_vpc.default.id

  ingress {
    description = "SSH (port-forward to the monitor)"
    from_port   = 22
    to_port     = 22
    protocol    = "tcp"
    cidr_blocks = [var.ssh_allowed_cidr]
  }
  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }
}

# Run stage, read by the guard every 5 min: "smoke" (first) stops at smoke_limit_usd, "live" at the live limit,
# "final" lets the final benchmarks spend the held-back 15%. Only make stage S=... and make final-benchmarks set it.
resource "aws_ssm_parameter" "stage" {
  name  = "/${var.project}/stage"
  type  = "String"
  value = var.initial_stage # smoke: the guard stops at smoke_limit_usd until make stage S=live
  lifecycle {
    ignore_changes = [value]
  }
}

resource "aws_instance" "gpu" {
  ami                                  = data.aws_ssm_parameter.dlami.value
  instance_type                        = local.p.instance_type
  key_name                             = aws_key_pair.me.key_name
  vpc_security_group_ids               = [aws_security_group.gpu.id]
  iam_instance_profile                 = aws_iam_instance_profile.gpu.name
  availability_zone                    = var.availability_zone == "" ? null : var.availability_zone
  instance_initiated_shutdown_behavior = var.use_spot ? null : "stop"

  dynamic "instance_market_options" {
    for_each = var.use_spot ? [1] : []
    content {
      market_type = "spot"
      spot_options {
        spot_instance_type             = "persistent" # comes back by itself after an interruption
        instance_interruption_behavior = "stop"       # an interruption stops it; the disk (weights, traces) stays
        max_price                      = tostring(local.p.od_usd_hour)
      }
    }
  }

  root_block_device {
    volume_type           = "gp3"
    volume_size           = var.root_volume_gb
    delete_on_termination = true
    encrypted             = true
  }

  metadata_options {
    http_tokens = "required" # IMDSv2 only
  }

  user_data = templatefile("${path.module}/user_data.sh.tftpl", {
    region              = var.region
    bucket              = local.bucket
    project             = var.project
    gpu_profile         = var.gpu_profile
    vllm_image          = var.vllm_image
    vllm_args           = local.p.vllm_args
    concurrency         = local.p.concurrency
    od_usd_hour         = local.p.od_usd_hour
    credit_usd          = var.credit_usd
    live_limit_usd      = local.live_limit_usd
    smoke_limit         = var.smoke_limit_usd
    idle_hours          = var.idle_stop_hours
    root_gb             = var.root_volume_gb
    start_learner       = var.start_learner ? 1 : 0
    weights_repo        = var.weights_repo
    hf_token_param      = var.hf_token_parameter
    stage_param         = aws_ssm_parameter.stage.name
    flotilla_ref        = var.flotilla_ref
    learner_repo        = var.learner_data_repo
    learner_path        = var.learner_data_path
    learner_stream      = var.learner_stream
    stream_repo         = var.learner_stream_repo
    learner_window      = var.learner_window
    learner_lam         = var.learner_lam
    learner_cost_unit   = var.learner_cost_unit
    learner_token_w     = var.learner_token_w
    learner_concurrency = var.learner_concurrency
    learner_timeout_s   = var.learner_timeout_s
    learner_ckpt_every  = var.learner_checkpoint_every
    learner_auto_decide = var.learner_auto_decide
    keep_running        = var.keep_running ? 1 : 0
    bundle_etag         = md5(join("", [for f in aws_s3_object.bundle : f.etag]))
  })
  user_data_replace_on_change = false

  tags = {
    Name = var.project
  }

  lifecycle {
    # a newer AMI, an edited script, a new Flotilla ref or a profile change never replaces or restarts the running
    # instance (and its disk); to change any of them on purpose, terraform apply -replace=aws_instance.gpu
    ignore_changes = [ami, user_data, user_data_base64, instance_type]
  }

  depends_on = [aws_s3_object.bundle]
}
