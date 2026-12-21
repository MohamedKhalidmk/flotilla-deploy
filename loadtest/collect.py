#!/usr/bin/env python3
"""Server-side numbers of one load run, from the hub's Prometheus.   collect.py <name> <start epoch> <end epoch>
Adds them to loadtest/out/<name>.json. PROM is the Prometheus address (default http://localhost:9090)."""
import json
import os
import sys
import urllib.parse
import urllib.request
from pathlib import Path

name, a, b = sys.argv[1], float(sys.argv[2]), float(sys.argv[3])
W, PROM, USD_HOUR = f"[{int(b - a)}s]", os.environ.get("PROM", "http://localhost:9090"), 1.861


def q(expr: str):
    u = PROM + "/api/v1/query?" + urllib.parse.urlencode({"query": expr, "time": b})
    r = json.load(urllib.request.urlopen(u, timeout=30))["data"]["result"]
    return r


def one(expr: str, nd: int = 3):
    r = q(expr)
    v = float(r[0]["value"][1]) if r else None
    return None if v is None or v != v else round(v, nd)


def pct(metric: str, sel: str = "") -> dict:
    return {f"p{int(x * 100)}": one(f"histogram_quantile({x}, sum by (le) (increase({metric}_bucket{sel}{W})))") for x in (.5, .95, .99)}


p = Path(__file__).parent / f"out/{name}.json"
d = json.loads(p.read_text())
answered = d["asked"] - d["failed"]
d["server"] = {
    "time_to_first_token_s": pct("vllm:time_to_first_token_seconds"),
    "tokens_per_second_written": one(f"sum(rate(vllm:generation_tokens_total{W}))", 1),
    "tokens_per_second_read": one(f"sum(rate(vllm:prompt_tokens_total{W}))", 1),
    "requests_running": {"avg": one(f"avg_over_time(sum(vllm:num_requests_running){W[:-1]}:5s])", 1), "max": one(f"max_over_time(sum(vllm:num_requests_running){W[:-1]}:5s])", 0)},
    "requests_waiting_max": one(f"max_over_time(sum(vllm:num_requests_waiting){W[:-1]}:5s])", 0),
    "gpu_percent": {"avg": one(f"avg_over_time(gpu_utilization_percent{W})", 1)},
    "gpu_memory_gib_max": one(f"max_over_time(gpu_memory_used_bytes{W}) / 2^30", 1),
    "gpu_watts_avg": one(f"avg_over_time(gpu_power_watts{W})", 0),
    "azure_aws_round_trip_s": pct("flotilla_qwen_ping_seconds"),
    "router_s": pct("flotilla_decide_seconds"),
    "api_copies_max": one(f'max_over_time(kube_deployment_status_replicas_available{{deployment="flotilla"}}{W})', 0),
    "first_route": {r["metric"]["route"]: round(float(r["value"][1])) for r in q(f"sum by (route) (increase(flotilla_step1_route_total{W}))") if float(r["value"][1]) > 0.5},
}
d["usd_per_1000"] = round(USD_HOUR * d["seconds"] / 3600 / answered * 1000, 2) if answered else None   # the GPU only
p.write_text(json.dumps(d, indent=1))
print(json.dumps({"name": name, "asked": d["asked"], "failed": d["failed"], "rps": round(d["requests_per_second"], 3), "p50": round(d["latency_s"]["med"], 1), "p99": round(d["latency_s"]["p(99)"], 1), "usd_per_1000": d["usd_per_1000"], **d["server"]}))
