"""Is the cluster really back after a VM start? Used by `make up` and `make status`.

    python3 ops/cluster_ready.py NODE SINCE_EPOCH   # exit 0 when ready, 1 when not yet; prints what is missing

Ready means: exactly one node, named NODE, Ready, with a heartbeat after SINCE; every pod that is not a finished
job Ready, with every container started after SINCE (so no status left over from before the stop); and /answer
through the flotilla Service returns 42. kubectl reads KUBECONFIG.
"""
import json
import subprocess
import sys
from datetime import datetime


def kubectl(*args, stdin=None):
    r = subprocess.run(["kubectl", *args], input=stdin, capture_output=True, text=True, timeout=60)
    return r.returncode, r.stdout


def ts(s):
    return datetime.fromisoformat(s.replace("Z", "+00:00")).timestamp()


def ask_answer():
    """POST /answer through a temporary port-forward to the flotilla Service (random local port); the answer or None."""
    import re
    import time
    import urllib.request
    pf = subprocess.Popen(["kubectl", "-n", "flotilla", "port-forward", "svc/flotilla", ":8000"],
                          stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True)
    try:
        line, t0 = "", time.time()
        while "Forwarding from" not in line and time.time() - t0 < 15 and pf.poll() is None:
            line = pf.stdout.readline()
        m = re.search(r"127\.0\.0\.1:(\d+)", line)
        if not m:
            return None
        req = urllib.request.Request(f"http://127.0.0.1:{m.group(1)}/answer",
                                     json.dumps({"question": "What is 6 times 7?"}).encode(),
                                     {"Content-Type": "application/json"})
        with urllib.request.urlopen(req, timeout=30) as r:
            return json.loads(r.read()).get("answer")
    except Exception:
        return None
    finally:
        pf.terminate()


def main():
    node, since = sys.argv[1], float(sys.argv[2])
    missing = []
    rc, out = kubectl("get", "nodes", "-o", "json")
    if rc:
        print("API not reachable yet"); return 1
    nodes = json.loads(out)["items"]
    names = [n["metadata"]["name"] for n in nodes]
    if names != [node]:
        missing.append(f"nodes are {names}, expected only {node}")
    for n in nodes:
        ready = next(c for c in n["status"]["conditions"] if c["type"] == "Ready")
        if ready["status"] != "True" or ts(ready["lastHeartbeatTime"]) < since:
            missing.append(f"node {n['metadata']['name']} not Ready since the start")
    rc, out = kubectl("get", "pods", "-A", "-o", "json")
    pods = [p for p in json.loads(out)["items"] if p["status"].get("phase") != "Succeeded"]
    for p in pods:
        name = f"{p['metadata']['namespace']}/{p['metadata']['name']}"
        cs = p["status"].get("containerStatuses") or []
        fresh = cs and all("running" in c["state"] and ts(c["state"]["running"]["startedAt"]) >= since for c in cs)
        if not (cs and all(c["ready"] for c in cs) and fresh):
            missing.append(f"pod {name} not Ready since the start")
    answer = ask_answer()
    if answer != "42":
        missing.append(f"/answer gave {answer!r}, expected '42'")
    if missing:
        print("not ready: " + "; ".join(missing[:4]) + (f" (+{len(missing) - 4} more)" if len(missing) > 4 else ""))
        return 1
    print(f"node {node} Ready, {len(pods)} pods Ready (all restarted since the start), /answer = 42")
    return 0


if __name__ == "__main__":
    sys.exit(main())
