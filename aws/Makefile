# Flotilla live RL on AWS: one GPU instance (vLLM + the route API + the learner + the monitor), S3 logs, budget guards.
# Run from aws/: make help. Free targets: help, check, quota, prices, keygen, init, plan, status, monitor, traces.
# Paid (the instance runs): up, resume. Stopping: pause, down.
# On the instance (the learner's pause hook, make -C /opt/flotilla-live pause) only pause applies: it files a pause
# request that flotilla-pause.path turns into drain, sync and stop.
SHELL   := /bin/bash
.ONESHELL:
.SHELLFLAGS := -eu -o pipefail -c
# STACK (2026-12-12): default is the first stack (terraform.tfvars, workspace default: the L4); STACK=l40s is the
# L40S stack (terraform/l40s.tfvars, workspace l40s, project flotilla-l40s, any region), apart from the first so
# both can exist while the L40S comes up. aws/.stack holds the stack the targets use when STACK is not given.
STACK   ?= $(or $(shell cat .stack 2>/dev/null),default)
VARS    := terraform/$(if $(filter default,$(STACK)),terraform.tfvars,$(STACK).tfvars)
VF      := $(if $(filter default,$(STACK)),,-var-file=$(STACK).tfvars)
# the region in the stack's tfvars, else us-east-1
REGION  ?= $(or $(shell sed -n 's/^region *= *"\([^"]*\)".*/\1/p' $(VARS) 2>/dev/null),us-east-1)
PROJECT ?= $(or $(shell sed -n 's/^project *= *"\([^"]*\)".*/\1/p' $(VARS) 2>/dev/null),flotilla-live)
# Terraform's AWS provider cannot read an `aws login` session: the CLI exports short-lived credentials into
# terraform's environment only (never a file or the screen); with keys or SSO in ~/.aws this just repeats them.
TF      := eval "$$(aws configure export-credentials --format env 2>/dev/null)" && TF_WORKSPACE=$(STACK) terraform -chdir=terraform
KEY     ?= $(HOME)/.ssh/flotilla-aws
# seconds make pause waits for runs in flight before it stops the instance anyway
PAUSE_WAIT ?= 900
AWS     := aws --region $(REGION)
ON_INSTANCE := $(if $(or $(FLOTILLA_ON_INSTANCE),$(wildcard /etc/flotilla-live.env)),1,)

ID  = $(shell $(TF) output -raw instance_id 2>/dev/null)
IP  = $(shell $(AWS) ec2 describe-instances --instance-ids $(ID) --query 'Reservations[0].Instances[0].PublicIpAddress' --output text 2>/dev/null)
SSH = ssh -i $(KEY) -o StrictHostKeyChecking=accept-new -o ConnectTimeout=10 ubuntu@$(IP)

.PHONY: seed help check quota prices keygen secrets init plan up pause resume down status monitor decide logs traces stage learner-on keep-running final-benchmarks refresh single

help:
	@grep -E '^## ' $(MAKEFILE_LIST) | sed 's/^## //'

## check             tools and credentials present (aws, terraform, ssh key)
check:
	@command -v aws >/dev/null || { echo "aws CLI missing (brew install awscli)"; exit 1; }
	command -v terraform >/dev/null || { echo "terraform missing"; exit 1; }
	$(AWS) sts get-caller-identity --query Arn --output text >/dev/null && echo "aws credentials ok"
	test -f $(KEY).pub && echo "ssh key ok" || echo "no ssh key: make keygen"

## quota             G vCPU quotas: us-east-1 on-demand (the run), us-west-2 spot (the fallback) (read-only)
quota:
	@echo "us-east-1 (the run, on-demand):"
	aws --region us-east-1 service-quotas get-service-quota --service-code ec2 --quota-code L-DB2E81BA \
	  --query 'Quota.[QuotaName,Value]' --output text
	echo "us-west-2 (the spot fallback):"
	aws --region us-west-2 service-quotas get-service-quota --service-code ec2 --quota-code L-3819A6DF \
	  --query 'Quota.[QuotaName,Value]' --output text
	echo "g6e.xlarge needs 4 vCPU."

## prices            current g6e.xlarge spot prices in us-east-1 and us-west-2 (read-only)
prices:
	@for r in us-east-1 us-west-2; do \
	  aws --region $$r ec2 describe-spot-price-history --instance-types g6e.xlarge --product-descriptions Linux/UNIX \
	    --start-time $$(date -u +%Y-%m-%dT%H:%M:%SZ) --query 'SpotPriceHistory[].[InstanceType,AvailabilityZone,SpotPrice]' \
	    --output text | sort; done
	echo "on-demand: g6e.xlarge 1.861 USD/h in us-east-1, us-east-2 and us-west-2 (the run's price)"

## keygen            SSH key for the instance at ~/.ssh/flotilla-aws (once)
keygen:
	@test -f $(KEY) || ssh-keygen -q -t ed25519 -f $(KEY) -C flotilla-aws
	echo "$(KEY).pub"

## secrets           HF read token into SSM (SecureString) through a hidden macOS dialog, piped, never in a file
secrets:
	@osascript -e 'text returned of (display dialog "Hugging Face read token for the private Flotilla repos (stored in AWS SSM as a SecureString)" default answer "" with hidden answer buttons {"Cancel","OK"} default button "OK")' \
	| "$$(sed -n '1s/^#!//p' "$$(python3 -c 'import os,shutil; print(os.path.realpath(shutil.which("aws")))')")" \
	  tools/put_secret.py --name /$(PROJECT)/hf_token --region $(REGION)

## init              terraform init
init:
	$(TF) init

## plan              terraform plan (free; shows what make up would create)
plan: check
	$(TF) plan $(VF) -var "ssh_allowed_cidr=$$(curl -s https://checkip.amazonaws.com)/32"

# Never two copies of the paid job: at most one Project-tagged instance alive, and it must be this state's.
single:
	@ids=$$($(AWS) ec2 describe-instances --filters Name=tag:Project,Values=$(PROJECT) \
	  Name=instance-state-name,Values=pending,running,stopping,stopped --query 'Reservations[].Instances[].InstanceId' --output text); \
	n=$$(echo $$ids | wc -w | tr -d ' '); mine="$(ID)"; \
	if [ "$$n" -gt 1 ] || { [ "$$n" -eq 1 ] && [ "$$ids" != "$$mine" ]; }; then \
	  echo "refusing: another $(PROJECT) instance exists ($$ids); only one may run"; exit 1; fi

## up                create everything and start the instance (PAID: the GPU bills from here)
up: check single
	$(TF) apply $(VF) -var "ssh_allowed_cidr=$$(curl -s https://checkip.amazonaws.com)/32"
	echo "first boot: weights (19.4 GB) and images take about 15-25 min; make status shows progress"

## pause             drain, wait for runs in flight (PAUSE_WAIT s), sync logs, stop the instance; the disk stays
pause:
ifeq ($(ON_INSTANCE),1)
	@mkdir -p /data/requests && touch /data/requests/pause && echo "pause requested: drain, sync, then the instance stops"
else
	@test "$$($(AWS) ec2 describe-instances --instance-ids $(ID) --query 'Reservations[0].Instances[0].State.Name' --output text)" = running \
	  || { echo "not running"; exit 0; }
	$(SSH) 'sudo FORCE=1 PAUSE_WAIT=$(PAUSE_WAIT) /opt/flotilla-live/instance/pause_self.sh' || true
	$(AWS) ec2 wait instance-stopped --instance-ids $(ID) && echo "stopped; only the disk bills now (about 0.40 USD a day)"
endif

## keep-running      ON=1: pauses on the instance (learner hook, smoke end) only sync, the instance stays up (idle watch
##                   still stops it after IDLE_STOP_HOURS); ON=0: they stop it again. make pause always stops.
keep-running:
	@case "$(ON)" in 1) $(SSH) 'sudo touch /data/state/keep_running' && echo "keep_running on";; \
	  0) $(SSH) 'sudo rm -f /data/state/keep_running' && echo "keep_running off";; *) echo "ON=1 or ON=0"; exit 1;; esac

## resume            start the stopped instance again (PAID), DECISION=next|repeat|stop answers the learner's pending decision
resume: single
	@case "$(DECISION)" in ""|next|repeat|stop) ;; *) echo "DECISION=next, repeat or stop"; exit 1;; esac
	$(AWS) ec2 start-instances --instance-ids $(ID) --query 'StartingInstances[0].CurrentState.Name' --output text
	$(AWS) ec2 wait instance-running --instance-ids $(ID)
	ip=$$($(AWS) ec2 describe-instances --instance-ids $(ID) --query 'Reservations[0].Instances[0].PublicIpAddress' --output text)
	echo "running at $$ip (a new address after every stop); vLLM is ready in about 3-5 min"
	cidr="$$(curl -s https://checkip.amazonaws.com)/32"
	$(TF) apply $(VF) -auto-approve -target=aws_security_group.gpu -var "ssh_allowed_cidr=$$cidr" >/dev/null && echo "ssh open for $$cidr"
	if [ -n "$(DECISION)" ]; then
	  for i in $$(seq 1 30); do ssh -i $(KEY) -o StrictHostKeyChecking=accept-new -o ConnectTimeout=5 ubuntu@$$ip true 2>/dev/null && break; sleep 10; done
	  echo '{"action": "$(DECISION)"}' | ssh -i $(KEY) ubuntu@$$ip 'sudo -u "#1000" tee /data/rl/decision.json' \
	    && echo "decision $(DECISION) written; the learner reads it once it is back up"
	fi

## down              delete the instance and its disk (weights re-download on the next make up); bucket, logs, budget stay
down:
	@reqs=$$($(AWS) ec2 describe-spot-instance-requests --filters Name=launch.key-name,Values=$(PROJECT) \
	  Name=state,Values=open,active,disabled --query 'SpotInstanceRequests[].SpotInstanceRequestId' --output text); \
	if [ -n "$$reqs" ]; then $(AWS) ec2 cancel-spot-instance-requests --spot-instance-request-ids $$reqs >/dev/null \
	  && echo "cancelled spot request $$reqs (a persistent request would start a new instance)"; fi
	$(TF) destroy $(VF) -target=aws_budgets_budget_action.stop_gpu -target=aws_instance.gpu \
	  -var "ssh_allowed_cidr=0.0.0.0/32"

## status            instance, spend against the limit, vLLM and API readiness, runs in flight, AWS Budget figure
status:
	@if [ -z "$(ID)" ]; then echo "no instance in the state (make up)"; exit 0; fi
	$(AWS) ec2 describe-instances --instance-ids $(ID) --query \
	  'Reservations[0].Instances[0].[InstanceId,InstanceType,InstanceLifecycle,State.Name,PublicIpAddress,LaunchTime]' --output text
	if [ "$$($(AWS) ec2 describe-instances --instance-ids $(ID) --query 'Reservations[0].Instances[0].State.Name' --output text)" = running ]; then \
	  $(SSH) 'cat /data/guard/spend.json 2>/dev/null || echo "guard: no ledger yet"; \
	    echo; systemctl is-active flotilla-weights flotilla-vllm flotilla-api flotilla-learner flotilla-guard | paste -sd" " -; \
	    curl -s 127.0.0.1:8000/ready || echo "route API not ready"; echo; curl -s 127.0.0.1:8000/inflight; echo; \
	    cat /data/rl/pending_decision.json 2>/dev/null && echo "  (waiting for make decide DECISION=next|repeat|stop)" || true'; fi
	$(AWS) budgets describe-budget --account-id $$($(AWS) sts get-caller-identity --query Account --output text) \
	  --budget-name $(PROJECT) --query 'Budget.CalculatedSpend.ActualSpend' --output text 2>/dev/null \
	  | sed 's/^/AWS Budget actual spend (lags up to a day): /' || true

## monitor           print the SSH port-forward for the monitor (localhost:8080) and the learner's metrics (9100)
monitor:
	@echo "ssh -i $(KEY) -N -L 8080:127.0.0.1:8080 -L 9100:127.0.0.1:9100 ubuntu@$(IP)"
	echo "then open http://localhost:8080 (metrics: http://localhost:9100/metrics.json)"

## decide            answer the learner's pending decision on a running instance: DECISION=next, repeat or stop
decide:
	@case "$(DECISION)" in next|repeat|stop) ;; *) echo "DECISION=next, repeat or stop"; exit 1;; esac
	echo '{"action": "$(DECISION)"}' | $(SSH) 'sudo -u "#1000" tee /data/rl/decision.json'

## logs              last lines of every service (S=flotilla-vllm for one)
logs:
	$(SSH) "sudo journalctl --no-pager -n 80 -u $${S:-flotilla-vllm -u flotilla-api -u flotilla-guard}"

## traces            trace rows from S3 to traces/ and traces/live_route_traces.parquet
traces:
	$(AWS) s3 sync s3://$$($(TF) output -raw bucket)/data/ traces/s3/ --exclude "*/models/*"
	python3 tools/traces_to_parquet.py traces/s3 traces/live_route_traces.parquet

## stage             set the guard's stage, S=smoke (cap smoke_limit_usd, the first stage) or S=live (credit minus 15%)
stage:
	@case "$(S)" in smoke|live) ;; *) echo "S=smoke or live (final: make final-benchmarks)"; exit 1;; esac
	$(AWS) ssm put-parameter --name /$(PROJECT)/stage --value $(S) --overwrite --query Version --output text

## learner-on        start the learner on the running instance and on every boot (the live run, once approved)
learner-on:
	$(SSH) 'sudo git -C /opt/flotilla rev-parse HEAD | sudo tee /data/state/flotilla_commit >/dev/null && sudo systemctl restart flotilla-api && for i in $$(seq 1 30); do curl -sf 127.0.0.1:8000/ready >/dev/null && break; sleep 2; done && sudo sed -i "s/^START_LEARNER=.*/START_LEARNER=1/" /etc/flotilla-live.env && sudo systemctl enable --now flotilla-learner && echo "learner started on $$(cut -c1-7 /data/state/flotilla_commit)"'

## final-benchmarks  let the final benchmarks spend the held-back 15% (stage final; the guard reads it within 5 min)
final-benchmarks:
	$(AWS) ssm put-parameter --name /$(PROJECT)/stage --value final --overwrite --query Version --output text

## refresh           push edited instance files and the vLLM flags (terraform apply), rerun bootstrap, restart services
refresh:
	$(TF) apply $(VF) -auto-approve -var "ssh_allowed_cidr=$$(curl -s https://checkip.amazonaws.com)/32"
	args="$$($(TF) output -raw vllm_args)"; \
	$(SSH) "sudo sed -i 's|^VLLM_ARGS=.*|VLLM_ARGS=\"$$args\"|' /etc/flotilla-live.env && grep ^VLLM_ARGS /etc/flotilla-live.env"
	$(SSH) 'sudo bash -c ". /etc/flotilla-live.env; aws s3 cp --quiet --recursive s3://$$BUCKET/bundle/ /opt/flotilla-live/ --region $$REGION && bash /opt/flotilla-live/instance/bootstrap.sh && systemctl restart flotilla-vllm flotilla-api flotilla-guard && if [ \"$${START_LEARNER:-0}\" = 1 ]; then systemctl restart flotilla-learner; fi"'

## seed              PRIOR=<usd>: spend carried from an earlier instance of the run (the L4) into this ledger, so the
##                   one budget (the guard and the learner) covers the whole run
seed:
	@test -n "$(PRIOR)" || { echo "PRIOR=<usd>"; exit 1; }
	$(SSH) 'sudo /opt/flotilla-live/instance/spend.sh seed --prior-usd $(PRIOR)'
