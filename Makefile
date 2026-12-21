# Stop and start the flotilla-k3s VM without losing anything (disk, static IP, cluster, runner all persist).
#   make down     stop the VM (only the disk and the reserved IP are billed while stopped)
#   make up       start it and wait until the node, every pod and the GitHub runner are ready
#   make status   VM state, node, pods and runner
# Settings below can be overridden (make up ACCOUNT=you@example.com) or put in Makefile.local (gitignored).

SHELL := /bin/bash
.SHELLFLAGS := -eu -o pipefail -c
-include Makefile.local

PROJECT    ?= your-gcp-project
ZONE       ?= us-west1-b
VM         ?= flotilla-k3s
ACCOUNT    ?=
REPO       ?= MohamedKhalidmk/flotilla-deploy
RUNNER     ?= flotilla-k3s
NODE       ?= flotilla-k3s.us-west1-b.c.$(PROJECT).internal
KUBECONFIG ?= $(HOME)/.kube/flotilla-gcp.yaml
export KUBECONFIG
# PROJECT, ZONE, VM: which VM. ACCOUNT: a gcloud account with access to PROJECT (empty: gcloud's active one).
# REPO, RUNNER: where the runner is registered. NODE: the k3s node name (pinned in k3s's config.yaml).
# KUBECONFIG: the cluster's kubeconfig (server = the static IP).

# Every gcloud call, and the VM's state (RUNNING, TERMINATED, ...).
GCLOUD  := gcloud --project $(PROJECT) $(if $(ACCOUNT),--account $(ACCOUNT))
VMSTATE  = $(GCLOUD) compute instances describe $(VM) --zone $(ZONE) --format='value(status)'
VMIP     = $(GCLOUD) compute instances describe $(VM) --zone $(ZONE) --format='value(networkInterfaces[0].accessConfigs[0].natIP)'
RUNNERQ  = gh api repos/$(REPO)/actions/runners --jq '.runners[] | select(.name=="$(RUNNER)") | "\(.status) busy=\(.busy)"'

.PHONY: down up status
.SILENT:

# Stop the VM and confirm it reached TERMINATED.
down:
	$(GCLOUD) compute instances stop $(VM) --zone $(ZONE) --quiet
	state=$$($(VMSTATE)); echo "VM $(VM): $$state"; [ "$$state" = TERMINATED ]

# Start the VM; wait until the node, every pod (restarted since this start) and /answer are ready and the runner is
# Idle on GitHub (ops/cluster_ready.py ignores status left over from before the stop); print the port-forwards.
up:
	t0=$$(date +%s); \
	$(GCLOUD) compute instances start $(VM) --zone $(ZONE) --quiet 2>&1 | grep "external IP" || true; \
	echo "VM $(VM): $$($(VMSTATE)) at $$($(VMIP))"; \
	echo "waiting for the cluster (node, every pod restarted since the start, /answer = 42)..."; \
	ok=0; for i in $$(seq 60); do if out=$$(python3 ops/cluster_ready.py $(NODE) $$t0); then ok=1; break; fi; sleep 10; done; \
	echo "$$out"; [ $$ok = 1 ]; \
	echo "waiting for the runner to be Idle on GitHub..."; \
	r=""; for i in $$(seq 60); do r=$$($(RUNNERQ)); [ "$$r" = "online busy=false" ] && break; sleep 5; done; \
	echo "runner $(RUNNER): $$r (Idle)"; [ "$$r" = "online busy=false" ]; \
	echo "up in $$(( $$(date +%s) - t0 )) s"
	echo
	echo "Port-forwards, each in its own terminal:"
	echo "  kubectl --kubeconfig $(KUBECONFIG) -n monitoring port-forward svc/monitoring-grafana 3000:80"
	echo "  kubectl --kubeconfig $(KUBECONFIG) -n mlflow port-forward svc/mlflow 5000:80"
	echo "  kubectl --kubeconfig $(KUBECONFIG) -n flotilla port-forward svc/flotilla 8000:8000"

# VM state and IP, then the node, pods and runner (node and pods only while the VM runs).
status:
	echo "VM $(VM): $$($(VMSTATE)) at $$($(VMIP))"
	if [ "$$($(VMSTATE))" = RUNNING ]; then \
	  kubectl get nodes; echo; \
	  kubectl get pods -A --field-selector=status.phase!=Succeeded; echo; \
	  python3 ops/cluster_ready.py $(NODE) 0 || true; \
	else echo "(VM not running: no node or pods to show)"; fi
	echo "runner $(RUNNER): $$($(RUNNERQ))"
