#!/bin/bash
# Runs on the GPU instance as root (serve.sh up sends it): serving only, with every guard on.
#   the learner and the old route API off; idle stop after IDLE_HOURS; the spend limit; the TLS port in front of vLLM
set -eu
IDLE_HOURS=$1 LIMIT_USD=$2
systemctl disable --now flotilla-learner flotilla-api 2>/dev/null || true
rm -f /data/state/keep_running
set_env() { sed -i "/^$1=/d" /etc/flotilla-live.env; echo "$1=$2" >> /etc/flotilla-live.env; }
set_env IDLE_STOP_HOURS "$IDLE_HOURS"; set_env LIVE_LIMIT_USD "$LIMIT_USD"; set_env START_LEARNER 0; set_env KEEP_RUNNING 0
HERE=/opt/flotilla-live/serve
install -m 755 "$HERE/idle_watch.py" /opt/flotilla-live/instance/idle_watch.py
chown -R root:root "$HERE/certs"; chmod 700 "$HERE/certs"; chmod 600 "$HERE"/certs/*
cat > /etc/systemd/system/flotilla-link.service <<U
[Unit]
Description=Flotilla: TLS with client certificates on 8443, in front of vLLM
After=docker.service
Requires=docker.service
[Service]
ExecStartPre=-/usr/bin/docker rm -f link
ExecStart=/usr/bin/docker run --rm --name link --network host -v $HERE/Caddyfile:/etc/caddy/Caddyfile:ro -v $HERE/certs:/certs:ro caddy:2.10.2-alpine
Restart=always
RestartSec=5
[Install]
WantedBy=multi-user.target
U
cat > /etc/systemd/system/flotilla-machine-metrics.service <<U
[Unit]
Description=Flotilla: GPU and spend metrics on 127.0.0.1:9400
[Service]
ExecStart=/usr/bin/python3 $HERE/machine_metrics.py
Restart=always
[Install]
WantedBy=multi-user.target
U
systemctl daemon-reload
systemctl enable --now flotilla-link flotilla-machine-metrics flotilla-idle flotilla-guard flotilla-vllm
systemctl restart flotilla-idle flotilla-guard
systemctl is-active flotilla-guard flotilla-idle flotilla-link flotilla-machine-metrics
systemctl is-active flotilla-learner && { echo "the learner is still running"; exit 1; } || true
