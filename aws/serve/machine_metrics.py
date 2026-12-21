#!/usr/bin/env python3
"""GPU and spend metrics for Prometheus on 127.0.0.1:9400: /gpu/metrics from nvidia-smi, /guard/metrics from the budget
guard's ledger. Standard library only."""
import json
import os
import subprocess
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

SPEND = os.environ.get("SPEND_FILE", "/data/guard/spend.json")
FIELDS = {"utilization.gpu": ("gpu_utilization_percent", 1), "memory.used": ("gpu_memory_used_bytes", 2**20),
          "memory.total": ("gpu_memory_total_bytes", 2**20), "power.draw": ("gpu_power_watts", 1),
          "temperature.gpu": ("gpu_temperature_celsius", 1)}


def gpu() -> str:
    out = subprocess.run(["nvidia-smi", "--query-gpu=" + ",".join(FIELDS), "--format=csv,noheader,nounits"],
                         capture_output=True, text=True, timeout=10, check=True).stdout
    vals = out.strip().splitlines()[0].split(",")
    return "".join(f"# TYPE {n} gauge\n{n} {float(v) * k}\n" for (n, k), v in zip(FIELDS.values(), vals))


def guard() -> str:
    d = json.load(open(SPEND))
    return "".join(f"# TYPE {n} gauge\n{n} {d[k]}\n" for n, k in (("aws_spent_usd", "budget_spent_usd"),
                                                                 ("aws_spend_limit_usd", "budget_limit_usd")) if k in d)


class H(BaseHTTPRequestHandler):
    def do_GET(self):
        try:
            body, code = {"/gpu/metrics": gpu, "/guard/metrics": guard}[self.path]().encode(), 200
        except KeyError:
            body, code = b"not found\n", 404
        except Exception as e:  # noqa: BLE001 - a missing driver or ledger is a failed scrape, not a crash
            body, code = f"{type(e).__name__}\n".encode(), 503
        self.send_response(code)
        self.send_header("Content-Type", "text/plain; version=0.0.4")
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, *a):
        pass


if __name__ == "__main__":
    ThreadingHTTPServer(("127.0.0.1", 9400), H).serve_forever()
