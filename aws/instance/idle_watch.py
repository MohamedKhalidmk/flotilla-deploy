#!/usr/bin/env python3
"""Idle watch: stops the instance after IDLE_STOP_HOURS (default 8) with nothing to do.

Busy means: a route API run in flight (GET /inflight), a request in vLLM, the learner service active and not waiting for a decision
(pending_decision.json), or a smoke test running. The
clock restarts at every busy check, so it counts from the end of the last work. While the instance is idle it only
bills the hourly price, so this bounds what a forgotten instance can cost (8 h x US$0.9776 = about US$7.82 on the L4;
the guard's spend cap still applies on top). Stops through the EC2 API, as the guard does."""
import json
import os
import subprocess
import time
import urllib.request
from pathlib import Path

ENV = dict(l.split("=", 1) for l in Path(os.environ.get("FLOTILLA_ENV", "/etc/flotilla-live.env")).read_text().split("\n")
           if "=" in l)
ENV = {k: v.strip('"') for k, v in ENV.items()}
DATA = Path(ENV.get("DATA", "/data"))
STATE = DATA / "state" / "idle.json"
IDLE_S = float(ENV.get("IDLE_STOP_HOURS", "8")) * 3600
TICK_S = 60


def busy() -> list[str]:
    why = []
    try:
        with urllib.request.urlopen("http://127.0.0.1:8000/inflight", timeout=5) as r:
            if json.loads(r.read())["in_flight"] > 0:
                why.append("runs in flight")
    except Exception:  # noqa: BLE001 - the API down is not work
        pass
    try:    # serving other clouds: vLLM itself says whether it is working
        with urllib.request.urlopen("http://127.0.0.1:8001/metrics", timeout=5) as r:
            if any(float(l.rsplit(" ", 1)[1]) > 0 for l in r.read().decode().splitlines()
                   if l.startswith(("vllm:num_requests_running", "vllm:num_requests_waiting"))):
                why.append("vLLM requests")
    except Exception:  # noqa: BLE001 - vLLM down or loading is not work
        pass
    # a learner waiting for the user's decision (pending_decision.json) is idle, not working
    if subprocess.run(["systemctl", "is-active", "--quiet", "flotilla-learner"]).returncode == 0 \
            and not (DATA / "rl" / "pending_decision.json").exists():
        why.append("learner active")
    if subprocess.run(["pgrep", "-f", "smoke/smoke.py"], capture_output=True).returncode == 0:
        why.append("smoke test running")
    return why


def main():
    if IDLE_S <= 0:     # IDLE_STOP_HOURS=0: never stop for idleness (the unattended run: only the budget stops)
        print("idle watch off (IDLE_STOP_HOURS=0)", flush=True)
        while True:     # stay up quietly: the unit restarts a script that exits
            time.sleep(86400)
    STATE.parent.mkdir(parents=True, exist_ok=True)
    last_busy = time.time()
    while True:
        now = time.time()
        why = busy()
        if why:
            last_busy = now
        idle_s = now - last_busy
        STATE.write_text(json.dumps({"busy": why, "idle_hours": round(idle_s / 3600, 3),
                                     "stop_after_hours": IDLE_S / 3600, "at": now}))
        if idle_s >= IDLE_S:
            subprocess.run(["systemctl", "start", "flotilla-sync.service"], timeout=300)
            iid = (DATA / "state" / "instance-id").read_text().strip()
            r = subprocess.run(["aws", "--region", ENV["REGION"], "ec2", "stop-instances", "--instance-ids", iid])
            if r.returncode != 0:
                subprocess.run(["shutdown", "-h", "now"])
            return
        time.sleep(TICK_S)


if __name__ == "__main__":
    main()
