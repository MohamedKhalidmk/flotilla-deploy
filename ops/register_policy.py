#!/usr/bin/env python3
"""Register a router policy file in MLflow and point an alias at it. Standard library only.
    kubectl -n mlflow port-forward svc/mlflow 5000:80 &
    python3 ops/register_policy.py policy.joblib [--note "stage 3, window 25"] [--metric test_accuracy=81.0 ...]"""
import argparse
import hashlib
import json
import time
import urllib.error
import urllib.request

ap = argparse.ArgumentParser()
ap.add_argument("file")
ap.add_argument("--url", default="http://localhost:5000")
ap.add_argument("--model", default="flotilla-router")
ap.add_argument("--alias", default="production")
ap.add_argument("--note", default="")
ap.add_argument("--metric", action="append", default=[])
a = ap.parse_args()


def call(method: str, path: str, body=None, raw: bytes | None = None, ok: tuple = ()):
    req = urllib.request.Request(a.url + path, raw if raw is not None else json.dumps(body).encode() if body else None,
                                 {"Content-Type": "application/octet-stream" if raw is not None else "application/json"},
                                 method=method)
    try:
        with urllib.request.urlopen(req, timeout=60) as r:
            return json.loads(r.read() or b"{}")
    except urllib.error.HTTPError as e:
        d = json.loads(e.read() or b"{}")
        if d.get("error_code") in ok:
            return None
        raise SystemExit(f"{method} {path}: {e.code} {d.get('message', '')[:300]}")


M = "/api/2.0/mlflow/"
blob = open(a.file, "rb").read()
sha = hashlib.sha256(blob).hexdigest()
exp = call("GET", M + f"experiments/get-by-name?experiment_name={a.model}", ok=("RESOURCE_DOES_NOT_EXIST",))
eid = exp["experiment"]["experiment_id"] if exp else call("POST", M + "experiments/create", {"name": a.model})["experiment_id"]
now = int(time.time() * 1000)
run = call("POST", M + "runs/create", {"experiment_id": eid, "start_time": now, "run_name": a.note or sha[:8]})["run"]["info"]
for m in a.metric:
    k, v = m.split("=", 1)
    call("POST", M + "runs/log-metric", {"run_id": run["run_id"], "key": k, "value": float(v), "timestamp": now})
where = run["artifact_uri"].split(":/", 1)[1].lstrip("/")       # mlflow-artifacts:/<experiment>/<run>/artifacts
call("PUT", f"/api/2.0/mlflow-artifacts/artifacts/{where}/policy.joblib", raw=blob)
call("POST", M + "runs/update", {"run_id": run["run_id"], "status": "FINISHED", "end_time": now})
call("POST", M + "registered-models/create", {"name": a.model}, ok=("RESOURCE_ALREADY_EXISTS",))
ver = call("POST", M + "model-versions/create", {"name": a.model, "source": run["artifact_uri"], "run_id": run["run_id"],
           "description": a.note, "tags": [{"key": "sha256", "value": sha}]})["model_version"]["version"]
call("POST", M + "registered-models/alias", {"name": a.model, "alias": a.alias, "version": ver})
print(f"{a.model} version {ver} is {a.alias} ({len(blob)} bytes, sha256 {sha[:12]})")
