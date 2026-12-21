#!/usr/bin/env bash
# Run ON the k3s VM, as a user with sudo, from a copy of runner/ (install.sh and deployer-rbac.yaml):
#   bash runner/install.sh
# It asks for a runner registration token only if the runner is not registered yet (hidden, never saved). Get one on
# your Mac:  gh api -X POST repos/MohamedKhalidmk/flotilla-deploy/actions/runners/registration-token --jq .token
# What it does, skipping any step already done (safe to rerun): a "ghrunner" user (no sudo), helm, the deployer
# ServiceAccount (admin of namespace flotilla only) and a kubeconfig for it in ghrunner's home, then the GitHub
# Actions runner (repo-scoped, label flotilla-k3s) as a service. Everything inside ghrunner's home runs as ghrunner.
set -euo pipefail
REPO_URL=https://github.com/MohamedKhalidmk/flotilla-deploy
HELM_VERSION=v4.3.3
RUNNER_DIR=/home/ghrunner/actions-runner
SERVICE=actions.runner.MohamedKhalidmk-flotilla-deploy.flotilla-k3s.service
HERE=$(cd "$(dirname "$0")" && pwd)
as_runner() { sudo -u ghrunner -H bash -c "$1"; }   # run a command as ghrunner, in ghrunner's home

# 1. the runner's own user, without sudo
if id ghrunner >/dev/null 2>&1; then echo "1. user ghrunner: exists"
else sudo useradd --create-home --shell /bin/bash ghrunner && echo "1. user ghrunner: created"; fi

# 2. helm (kubectl comes with k3s)
if helm version --short 2>/dev/null | grep -q "$HELM_VERSION"; then echo "2. helm $HELM_VERSION: installed"
else
  curl -fsSL "https://get.helm.sh/helm-$HELM_VERSION-linux-amd64.tar.gz" -o /tmp/helm.tgz
  curl -fsSL "https://get.helm.sh/helm-$HELM_VERSION-linux-amd64.tar.gz.sha256sum" -o /tmp/helm.sha
  (cd /tmp && sed "s|helm-$HELM_VERSION-linux-amd64.tar.gz|helm.tgz|" helm.sha | sha256sum -c -)
  tar -xzf /tmp/helm.tgz -C /tmp && sudo install /tmp/linux-amd64/helm /usr/local/bin/helm && echo "2. helm $HELM_VERSION: installed now"
fi

# 3. the deployer ServiceAccount (apply is idempotent) and a kubeconfig for it (local API only, never exposed)
sudo k3s kubectl apply -f "$HERE/deployer-rbac.yaml" | sed 's/^/3. /'
if sudo test -s /home/ghrunner/.kube/config; then echo "3. kubeconfig for deployer: exists"
else
  for i in $(seq 30); do sudo k3s kubectl -n flotilla get secret deployer-token -o jsonpath='{.data.token}' | grep -q . && break; sleep 1; done
  SA_TOKEN=$(sudo k3s kubectl -n flotilla get secret deployer-token -o jsonpath='{.data.token}' | base64 -d)
  CA=$(sudo k3s kubectl -n flotilla get secret deployer-token -o jsonpath='{.data.ca\.crt}')
  as_runner 'mkdir -p ~/.kube && umask 077 && cat > ~/.kube/config' <<KCFG
apiVersion: v1
kind: Config
clusters:
- name: k3s
  cluster: {server: "https://127.0.0.1:6443", certificate-authority-data: "$CA"}
users:
- name: deployer
  user: {token: "$SA_TOKEN"}
contexts:
- name: deployer
  context: {cluster: k3s, user: deployer, namespace: flotilla}
current-context: deployer
KCFG
  unset SA_TOKEN
  echo "3. kubeconfig for deployer: written"
fi

# 4. the runner files, downloaded and unpacked by ghrunner
if sudo test -x "$RUNNER_DIR/config.sh"; then echo "4. runner files: present"
else
  VER=$(curl -fsSL https://api.github.com/repos/actions/runner/releases/latest | python3 -c 'import json,sys; print(json.load(sys.stdin)["tag_name"].lstrip("v"))')
  as_runner "set -e; mkdir -p ~/actions-runner && cd ~/actions-runner && \
    curl -fsSL -o runner.tgz https://github.com/actions/runner/releases/download/v$VER/actions-runner-linux-x64-$VER.tar.gz && \
    tar -xzf runner.tgz && rm runner.tgz"
  echo "4. runner files: v$VER unpacked"
fi

# 5. registration with GitHub, by ghrunner; the token is asked only here
if sudo test -f "$RUNNER_DIR/.runner"; then echo "5. runner registration: already registered"
else
  read -rsp "Runner registration token: " REG_TOKEN; echo
  [ -n "$REG_TOKEN" ] || { echo "no token"; exit 1; }
  sudo -u ghrunner -H env REG_TOKEN="$REG_TOKEN" bash -c "cd ~/actions-runner && \
    ./config.sh --unattended --url $REPO_URL --token \"\$REG_TOKEN\" --name flotilla-k3s --labels flotilla-k3s --replace"
  unset REG_TOKEN
  echo "5. runner registration: done"
fi
as_runner 'cd ~/actions-runner && (grep -q "^KUBECONFIG=" .env 2>/dev/null || echo KUBECONFIG=/home/ghrunner/.kube/config >> .env)'
echo "5. runner jobs use KUBECONFIG=/home/ghrunner/.kube/config"

# 6. the service: svc.sh needs root, run from the runner's directory
if systemctl list-unit-files "$SERVICE" --no-legend 2>/dev/null | grep -q "$SERVICE"; then echo "6. service: installed"
else sudo bash -c "cd $RUNNER_DIR && ./svc.sh install ghrunner" >/dev/null && echo "6. service: installed now"; fi
sudo bash -c "cd $RUNNER_DIR && ./svc.sh start" >/dev/null
echo "6. service: $(systemctl is-active "$SERVICE")"
