"""A stand-in for the Flotilla API, for tests: same endpoints, reply shape, status codes and metric names as the real
service (service/ in the Flotilla repo), with a made-up router. It picks a route from a small JSON policy and asks the
model server once per route. It runs no tools and loads no encoder, so it says nothing about accuracy or speed.

    python -m service.app policy.json     writes a made-up policy"""
import json
import os
import re
import sys
import time
import zlib

import httpx
from fastapi import FastAPI, HTTPException, Request, Response
from prometheus_client import CONTENT_TYPE_LATEST, CollectorRegistry, Counter, Gauge, Histogram, generate_latest
from pydantic import BaseModel

QWEN_URL = os.environ.get("QWEN_URL", "http://localhost:8001/v1")
MODEL = os.environ.get("QWEN_MODEL", "qwen")
POLICY_PATH = os.environ.get("POLICY_PATH", "")
ANSWER_TIMEOUT_S = float(os.environ.get("ANSWER_TIMEOUT_S", "1800"))
MAX_IN_FLIGHT = int(os.environ.get("MAX_IN_FLIGHT", "64"))
# without a policy: one Deep call, never a second route, like the real service
POLICY = json.load(open(POLICY_PATH)) if POLICY_PATH else {"routes": ["deep"], "second_route_below": 0.0}

REG = CollectorRegistry()
SECONDS = (0.05, 0.25, 1, 2.5, 5, 10, 20, 30, 45, 60, 90, 120, 180, 300, 600, 1800)
REQUESTS = Counter("flotilla_requests_total", "HTTP requests", ["path", "status"], registry=REG)
LATENCY = Histogram("flotilla_request_seconds", "HTTP request time", ["path"], registry=REG, buckets=SECONDS)
ROUTES = Counter("flotilla_route_total", "Questions answered, by the route picked", ["route"], registry=REG)
STEP1 = Counter("flotilla_step1_route_total", "First route picked", ["route"], registry=REG)
ESCALATED = Counter("flotilla_escalations_total", "Questions sent to a second route", ["first", "second"], registry=REG)
TOKENS = Counter("flotilla_tokens_total", "Model tokens used by /answer", ["direction"], registry=REG)
DECIDE = Histogram("flotilla_decide_seconds", "Router time per question", registry=REG)
PING = Histogram("flotilla_qwen_ping_seconds", "Round trip of a small request to the model server", registry=REG)
IN_FLIGHT = Gauge("flotilla_in_flight", "Questions being answered now", registry=REG)
INFO = Gauge("flotilla_policy_info", "The router policy in use", ["version"], registry=REG)
INFO.labels(os.environ.get("POLICY_VERSION", "none")).set(1)

app = FastAPI(title="Flotilla (stand-in)")
qwen = httpx.AsyncClient(base_url=QWEN_URL, timeout=ANSWER_TIMEOUT_S, limits=httpx.Limits(max_connections=None))
in_flight = 0


class AnswerIn(BaseModel):
    question: str
    task_type: str | None = None
    options: list[str] | None = None


@app.middleware("http")
async def measure(request: Request, call_next):
    path, t0 = request.url.path, time.time()
    response = await call_next(request)
    if path != "/metrics":
        label = path if path in {"/answer", "/health", "/ready"} else "other"
        LATENCY.labels(label).observe(time.time() - t0)
        REQUESTS.labels(label, str(response.status_code)).inc()
    return response


@app.get("/metrics")
def metrics():
    return Response(generate_latest(REG), media_type=CONTENT_TYPE_LATEST)


@app.get("/health")
def health():
    return {"ok": True}


@app.get("/ready")
async def ready():
    t0 = time.time()
    try:
        (await qwen.get("/models", timeout=4)).raise_for_status()
    except httpx.HTTPError:
        raise HTTPException(503, "Qwen unavailable")
    PING.observe(time.time() - t0)
    return {"ready": True}


async def ask(question: str) -> tuple[str, dict]:
    """One model call: the final_answer in the reply, and the token counts."""
    try:
        r = await qwen.post("/chat/completions", json={"model": MODEL, "messages": [{"role": "user", "content": question}]})
        r.raise_for_status()
    except httpx.TimeoutException:
        raise HTTPException(504, "No answer in time")
    except httpx.HTTPError:          # unreachable, or a wrong model name
        raise HTTPException(503, "Qwen unavailable")
    d = r.json()
    found = re.findall(r'"final_answer": *"([^"]*)"', d["choices"][0]["message"]["content"] or "")
    return (found[-1] if found else ""), d["usage"]


@app.post("/answer")
async def answer(q: AnswerIn):
    global in_flight
    if in_flight >= MAX_IN_FLIGHT:
        raise HTTPException(503, "Busy", headers={"Retry-After": "5"})
    in_flight += 1
    IN_FLIGHT.set(in_flight)
    try:
        t0, names = time.time(), POLICY["routes"]
        h = zlib.crc32(q.question.encode())       # made up, but the same question always goes the same way
        steps, p_right = [names[h % len(names)]], (h >> 8) % 100 / 100
        if p_right < POLICY["second_route_below"]:
            steps.append(names[(h + 1) % len(names)])
            ESCALATED.labels(*steps).inc()
        DECIDE.observe(time.time() - t0)
        STEP1.labels(steps[0]).inc()
        out = 0
        for _ in steps:
            text, use = await ask(q.question)
            out += use["completion_tokens"]
            TOKENS.labels("out").inc(use["completion_tokens"])
            TOKENS.labels("in").inc(use["prompt_tokens"])
        ROUTES.labels(steps[-1]).inc()
        return {"route": steps[-1], "answer": text, "tokens_out": out, "seconds": round(time.time() - t0, 3),
                "routes": steps, "escalated": len(steps) > 1, "p_right": p_right if POLICY_PATH else None}
    finally:
        in_flight -= 1
        IN_FLIGHT.set(in_flight)


if __name__ == "__main__":
    with open(sys.argv[1], "w") as f:
        json.dump({"routes": ["deep", "tools", "self_check", "forced_code"], "second_route_below": 0.4}, f)
