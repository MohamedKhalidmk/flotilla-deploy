#!/bin/bash
# Runs as root on every boot; installs k3s only once.
set -euo pipefail
command -v k3s >/dev/null && exit 0

# Public IP from the metadata server, so the API certificate is valid for it.
EXT_IP=$(curl -s -H 'Metadata-Flavor: Google' \
  http://metadata.google.internal/computeMetadata/v1/instance/network-interfaces/0/access-configs/0/external-ip)

# The admin kubeconfig is root-only (0600): other users on the VM, such as the GitHub runner, cannot read it.
# Copy it over SSH with sudo (the fetch_kubeconfig output does). Set in k3s's config file, not as a flag.
mkdir -p /etc/rancher/k3s
printf 'write-kubeconfig-mode: "0600"\n' > /etc/rancher/k3s/config.yaml
# A fixed node name: just after a stop/start the hostname can be short, and k3s would register a second node
# (local volumes are tied to the node's name).
printf 'node-name: "flotilla-k3s"\n' >> /etc/rancher/k3s/config.yaml

# Install k3s (stable channel) as a single-node server.
curl -sfL https://get.k3s.io | INSTALL_K3S_CHANNEL=stable \
  INSTALL_K3S_EXEC="server --tls-san ${EXT_IP}" sh -
