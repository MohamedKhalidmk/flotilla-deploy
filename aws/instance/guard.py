#!/usr/bin/env python3
"""Budget guard on the GPU instance: stops the instance at the spend limit.

Spend is the shared ledger /data/rl/spend.json (Flotilla flotilla/rl/spend.py): running hours x the hourly price plus
the disk for every day since the first tick. The flotilla-spend timer ticks it every 60 s from boot and the learner
reads the same file, so the guard and the learner agree. Every 60 s the guard runs `spend check --limit <limit>`
(which ticks too; exit 3 = at or over the limit). Limits by stage (SSM /flotilla-live/stage): "smoke" (the first
stage) SMOKE_LIMIT_USD, "live" (make stage S=live) LIVE_LIMIT_USD (credit minus the 15% held back), "final"
(make final-benchmarks) the credit minus FINAL_MARGIN_USD; an unknown or unreadable stage keeps the last one read,
starting from smoke. The ledger counts from the first tick, so the smoke test's spend counts toward the live limit.

At the limit: mark draining, sync /data to S3, stop this instance through the EC2 API (shutdown if that fails).
If the check cannot run CHECK_FAILS times in a row, the guard stops the instance too: an unwatched instance must not
keep billing. The ledger is mirrored to s3://<bucket>/guard/spend.json and restored from there when /data has none
(a new instance after make down). Also writes /data/guard/spend.json (the check's summary with the stage and limit,
for make status) and price.json (the hourly price, for the route API's per-run cost).
The AWS Budget action stops the instance too, a day late at worst; this guard is the one that acts on time."""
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
G = DATA / "guard"
LEDGER = DATA / "rl" / "spend.json"
SPEND, PRICE = G / "spend.json", G / "price.json"
SPEND_SH = os.environ.get("SPEND_SH", "/opt/flotilla-live/instance/spend.sh")
REGION, BUCKET = ENV["REGION"], ENV["BUCKET"]
OD = float(ENV["OD_USD_HOUR"])
CREDIT, LIVE_LIMIT = float(ENV["CREDIT_USD"]), float(ENV["LIVE_LIMIT_USD"])
SMOKE_LIMIT = float(ENV.get("SMOKE_LIMIT_USD", "4.5"))
FINAL_MARGIN_USD = 3.0          # room for billing lag and the disk after the final stop
TICK_S, STAGE_EVERY_S = 60, 300
CHECK_FAILS = 5                 # checks failed in a row before the guard stops the instance anyway


def imds(path: str) -> str:
    tok = urllib.request.urlopen(urllib.request.Request("http://169.254.169.254/latest/api/token", method="PUT",
                                 headers={"X-aws-ec2-metadata-token-ttl-seconds": "300"}), timeout=2).read().decode()
    return urllib.request.urlopen(urllib.request.Request(f"http://169.254.169.254/latest/meta-data/{path}",
                                  headers={"X-aws-ec2-metadata-token": tok}), timeout=2).read().decode()


def aws(*args: str) -> str:
    return subprocess.run(["aws", "--region", REGION, "--output", "json", *args], check=True, capture_output=True,
                          text=True, timeout=60).stdout


def write(p: Path, d: dict):
    p.parent.mkdir(parents=True, exist_ok=True)
    tmp = p.with_suffix(".tmp")
    tmp.write_text(json.dumps(d, indent=1))
    tmp.replace(p)


def stage() -> str | None:
    """The stage in SSM; None when it cannot be read (the guard keeps the stage it had)."""
    try:
        return json.loads(aws("ssm", "get-parameter", "--name", ENV["STAGE_PARAM"]))["Parameter"]["Value"]
    except Exception:  # noqa: BLE001
        return None


def limit_for(st: str) -> float:
    """smoke: SMOKE_LIMIT_USD (the smoke test's cap); live: credit minus the 15% held back; final: credit minus the
    margin. An unknown stage gets the smallest limit."""
    return {"smoke": SMOKE_LIMIT, "live": LIVE_LIMIT, "final": CREDIT - FINAL_MARGIN_USD}.get(st, SMOKE_LIMIT)


def check(limit: float) -> tuple[bool, dict]:
    """flotilla.rl.spend check: (over the limit, its summary). Raises when the check itself fails."""
    r = subprocess.run([SPEND_SH, "check", "--limit", f"{limit:.4f}"], capture_output=True, text=True, timeout=60)
    if r.returncode not in (0, 3):
        raise RuntimeError(f"spend check exited {r.returncode}: {r.stderr.strip()[-300:]}")
    return r.returncode == 3, json.loads(r.stdout.strip().splitlines()[-1])


def restore_ledger():
    if not LEDGER.exists():
        try:
            LEDGER.parent.mkdir(parents=True, exist_ok=True)
            aws("s3", "cp", f"s3://{BUCKET}/guard/spend.json", str(LEDGER))
            os.chown(LEDGER, 1000, 1000)   # the ledger's writers run as uid 1000 (spend.sh, the learner)
        except Exception:  # noqa: BLE001 - none in S3 either: the first tick starts a new ledger
            pass


def stop_self(reason: str):
    (DATA / "state").mkdir(parents=True, exist_ok=True)
    (DATA / "state/draining").touch()
    write(G / "stopped.json", {"reason": reason, "at": time.time()})
    subprocess.run(["systemctl", "start", "flotilla-sync.service"], timeout=300)
    try:
        aws("ec2", "stop-instances", "--instance-ids", imds("instance-id"))
    except Exception:  # noqa: BLE001
        subprocess.run(["shutdown", "-h", "now"])


def main():
    G.mkdir(parents=True, exist_ok=True)
    write(PRICE, {"usd_per_hour": OD, "at": time.time()})
    restore_ledger()
    st, t_stage, fails = "smoke", 0.0, 0   # until SSM answers: the smallest limit
    while True:
        now = time.time()
        if now - t_stage > STAGE_EVERY_S:
            st, t_stage = stage() or st, now
        limit = limit_for(st)
        try:
            over, summary = check(limit)
            fails = 0
        except Exception as e:  # noqa: BLE001
            fails += 1
            write(SPEND, {"error": str(e)[:300], "failed_checks": fails, "stage": st, "budget_limit_usd": limit, "at": now})
            if fails >= CHECK_FAILS:
                stop_self(f"spend check failed {fails} times in a row: {str(e)[:200]}")
                return
            time.sleep(TICK_S)
            continue
        write(SPEND, {**summary, "budget_spent_usd": summary["spent_usd"], "budget_limit_usd": limit, "stage": st,
                      "credit_usd": CREDIT, "reserve_usd": round(CREDIT - LIVE_LIMIT, 2), "at": now})
        try:
            aws("s3", "cp", str(LEDGER), f"s3://{BUCKET}/guard/spend.json")
        except Exception:  # noqa: BLE001
            pass
        if over:
            stop_self(f"spent {summary['spent_usd']:.2f} >= limit {limit:.2f} (stage {st})")
            return
        time.sleep(TICK_S)


if __name__ == "__main__":
    main()
