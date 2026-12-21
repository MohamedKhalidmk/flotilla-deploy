#!/usr/bin/env python3
"""The small accuracy check: 60 public questions through the live API, graded with Flotilla's own graders and IFEval's
official checker. Keeps no question or answer text, only right or wrong, the routes and the time.
    ROUTER_DIR=<flotilla checkout> python3 loadtest/accuracy.py <api ip[:port]> [users]
Needs the checkout's packages plus lm-eval, immutabledict, langdetect and nltk (for IFEval)."""
import http.client
import importlib.util
import json
import math
import os
import socket
import ssl
import sys
import time
import types
from collections import defaultdict
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

sys.path.insert(0, os.environ["ROUTER_DIR"])
from flotilla.core import scoring  # noqa: E402

HERE, CERTS, NAME = Path(__file__).parent, Path(os.environ.get("CERTS", Path.home() / ".flotilla-certs")), "api.flotilla.internal"
IP, _, PORT = sys.argv[1].partition(":")
ctx = ssl.create_default_context(cafile=str(CERTS / "ca.crt"))
ctx.load_cert_chain(str(CERTS / "laptop.crt"), str(CERTS / "laptop.key"))


def ifeval_utils():
    """IFEval's checker files from lm-eval, without importing the rest of that package."""
    root = Path(importlib.util.find_spec("lm_eval").submodule_search_locations[0]) / "tasks/ifeval"
    for name in ("lm_eval", "lm_eval.tasks", "lm_eval.tasks.ifeval"):
        sys.modules[name] = m = types.ModuleType(name)
        m.__path__ = [str(root)] if name.endswith("ifeval") else []
    import lm_eval.tasks.ifeval.utils as u
    return u


def ask(q: dict) -> dict:
    raw = socket.create_connection((IP, int(PORT or 443)), 10)
    raw.setsockopt(socket.SOL_SOCKET, socket.SO_KEEPALIVE, 1)
    c = http.client.HTTPSConnection(NAME, context=ctx)
    c.sock = ctx.wrap_socket(raw, server_hostname=NAME)
    c.sock.settimeout(1900)
    body = {k: q[k] for k in ("question", "task_type", "options") if q.get(k)}
    c.request("POST", "/answer", json.dumps(body), {"Content-Type": "application/json"})
    r = c.getresponse()
    d = r.read()
    if r.status != 200:
        return {"status": r.status}
    return {"status": 200, **json.loads(d)}


def right(q: dict, answer: str) -> bool:
    item = {"task": q["question"], "gold": q["gold"], "item_id": "0"}
    if q["task_type"] == "math":
        return scoring.math_verify(answer, item)["correct"]
    if q["task_type"] == "science_mc":
        return scoring.mc_letter(answer, item)["correct"]
    g = q["gold"]
    kw = [{k: v for k, v in (d or {}).items() if v is not None} for d in g["kwargs"]]
    return scoring.ifeval(answer, {**item, "instruction_id_list": g["ids"], "kwargs": kw})["correct"]


def interval(k: int, n: int) -> list[float]:   # Wilson, 95%
    z, p = 1.96, k / n
    m, h = (p + z * z / (2 * n)) / (1 + z * z / n), z * math.sqrt(p * (1 - p) / n + z * z / (4 * n * n)) / (1 + z * z / n)
    return [round(100 * (m - h), 1), round(100 * (m + h), 1)]


if __name__ == "__main__":
    ifeval_utils()
    qs = json.loads((HERE / "accuracy.json").read_text())
    t0 = time.time()
    with ThreadPoolExecutor(int(sys.argv[2]) if len(sys.argv) > 2 else 8) as ex:
        out = list(ex.map(ask, qs))
    rows, by = [], defaultdict(list)
    for q, a in zip(qs, out):
        ok = a["status"] == 200 and right(q, a["answer"])
        rows.append({"task_type": q["task_type"], "status": a["status"], "correct": ok,
                     **{k: a.get(k) for k in ("routes", "escalated", "p_right", "tokens_out", "seconds")}})
        by[q["task_type"]].append(ok)
    k, n = sum(r["correct"] for r in rows), len(rows)
    res = {"questions": n, "right": k, "accuracy": round(100 * k / n, 1), "interval_95": interval(k, n),
           "by_type": {t: f"{sum(v)}/{len(v)}" for t, v in by.items()}, "failed_requests": sum(r["status"] != 200 for r in rows),
           "escalated": sum(bool(r["escalated"]) for r in rows), "minutes": round((time.time() - t0) / 60, 1)}
    (HERE / "out").mkdir(exist_ok=True)
    (HERE / "out/accuracy.json").write_text(json.dumps({"summary": res, "rows": rows}, indent=1))
    print(json.dumps(res))
