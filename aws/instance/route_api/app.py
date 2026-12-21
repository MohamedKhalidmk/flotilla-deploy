"""The Flotilla route API on the GPU instance: the 7 routes of configs/route_sets/router_7.json, each run by Flotilla's
own code (flotilla.core.system.answer with configs/systems/qwen_strategy_<route>.json, the run-03 and forced-pilot
path), against the local vLLM server (served name qwen_w4a16).

    POST /run   {"id", "question", "task_type", "route", "source"?, "options"?, "public_tests"?, "step"?, "parent_run_id"?}
                -> the log row (trace_row.ROW_FIELDS), which is also what flotilla/rl/env.LiveEnv reads
    POST /label {"run_id", "id", "route", "correct"}   the learner's grade, appended to the label log
    GET  /health, /ready (vLLM answers), /routes

Every run appends its row to /data/traces/traces-<UTC hour>.jsonl and its full trace to /data/full/full-<UTC hour>.jsonl;
flotilla-sync copies /data to S3 every 2 minutes. While /data/state/draining exists (a spot interruption notice or a
pause), /run answers 503 so the learner waits instead of losing a question."""
import asyncio
import json
import os
import threading
import time
import uuid
from pathlib import Path

from fastapi import FastAPI, HTTPException
from pydantic import BaseModel

import trace_row

FLOTILLA = Path(os.environ.get("FLOTILLA_DIR", "/opt/flotilla"))
DATA = Path(os.environ.get("DATA", "/data"))
VLLM_URL = os.environ.get("VLLM_URL", "http://127.0.0.1:8001/v1")
SERVED = os.environ.get("SERVED_NAME", "qwen_w4a16")
OD_USD_HOUR = float(os.environ.get("OD_USD_HOUR", "0") or 0)
INSTANCE_TYPE = os.environ.get("INSTANCE_TYPE", "")
GPU_PROFILE = os.environ.get("GPU_PROFILE", "")
FLOTILLA_REF = os.environ.get("FLOTILLA_REF", "")
MAX_TOKENS = int(os.environ.get("MAX_TOKENS", "0") or 0)   # 0 = the route config's own (32,768)
ROUTES = [r["route"] for r in json.loads((FLOTILLA / "configs/route_sets/router_7.json").read_text())["routes"]]

app = FastAPI(title="Flotilla routes")
_lock = threading.Lock()


class RunIn(BaseModel):
    id: str
    question: str
    task_type: str = "general"
    route: str
    source: str | None = None
    options: list[str] | None = None
    public_tests: list[dict] | None = None
    step: int = 1
    parent_run_id: str | None = None


class LabelIn(BaseModel):
    run_id: str
    id: str
    route: str
    correct: bool


class Share:
    """GPU time shared out among the runs in flight: every interval is split equally among the runs active in it,
    so the shares of all runs add up to the time the GPU was busy, and shared_cost_usd adds up to the instance bill."""

    def __init__(self):
        self.active: dict[str, float] = {}
        self.t = time.monotonic()
        self.lock = threading.Lock()

    def _tick(self):
        now = time.monotonic()
        if self.active:
            dt = (now - self.t) / len(self.active)
            for k in self.active:
                self.active[k] += dt
        self.t = now

    def start(self, k: str):
        with self.lock:
            self._tick()
            self.active[k] = 0.0

    def stop(self, k: str) -> float:
        with self.lock:
            self._tick()
            return self.active.pop(k)


SHARE = Share()


def usd_per_hour() -> float:
    """This hour's price: the guard writes the current spot price to /data/guard/price.json; on-demand otherwise."""
    try:
        return float(json.loads((DATA / "guard/price.json").read_text())["usd_per_hour"])
    except (OSError, ValueError, KeyError):
        return OD_USD_HOUR


def config(route: str):
    from flotilla.core import system
    conf = json.loads((FLOTILLA / f"configs/systems/qwen_strategy_{route}.json").read_text())
    (name, srv), = conf["servers"].items()
    conf["servers"] = {name: {**srv, "url": VLLM_URL, "model": SERVED}}
    if MAX_TOKENS:
        conf["max_tokens"] = min(conf.get("max_tokens", MAX_TOKENS), MAX_TOKENS)
    return system.SystemConfig(**{k: v for k, v in conf.items() if k not in ("name", "notes")})


def route_dict(task_type: str) -> dict:
    """What run-03 and the forced pilot passed to system.answer: the known task type and the legacy decision table."""
    from flotilla.legacy.router_a import DEFAULT_TABLE
    r = DEFAULT_TABLE.get(task_type, DEFAULT_TABLE["general"])
    return {"router": "known-task-type", "task_type": task_type, "models": r["models"], "tools": r["tools"]}


def append(kind: str, rec: dict):
    hour = time.strftime("%Y%m%d-%H", time.gmtime())
    d = DATA / kind
    d.mkdir(parents=True, exist_ok=True)
    with _lock, open(d / f"{kind}-{hour}.jsonl", "a") as f:
        f.write(json.dumps(rec, ensure_ascii=False, default=str) + "\n")


@app.get("/health")
def health():
    return {"ok": True}


@app.get("/ready")
async def ready():
    from openai import AsyncOpenAI
    try:
        await AsyncOpenAI(base_url=VLLM_URL, api_key="none", timeout=5).models.list()
    except Exception:
        raise HTTPException(503, "vLLM not ready")
    return {"ready": True, "routes": ROUTES}


@app.get("/routes")
def routes():
    return {"routes": ROUTES}


@app.get("/inflight")
def inflight():
    """Runs still going (make pause waits for 0 before it stops the instance)."""
    return {"in_flight": len(SHARE.active), "draining": (DATA / "state/draining").exists()}


@app.post("/run")
async def run(q: RunIn) -> dict:
    from flotilla.core import system
    from flotilla.core.trace import Trace
    if (DATA / "state/draining").exists():
        raise HTTPException(503, "draining (spot interruption or pause); retry after resume")
    if q.route not in ROUTES:
        raise HTTPException(400, f"route {q.route!r} is not one of {ROUTES}")
    cfg = config(q.route)
    calls = {"n": 0}

    def after(_server, resp):   # called after every call try, failed ones too; count the calls that answered
        if not isinstance(resp, Exception):
            calls["n"] += 1

    cfg.after_call = after
    run_id = uuid.uuid4().hex[:12]
    ts = time.time()
    tr = Trace(run_id=run_id, protocol_version=cfg.protocol_version,
               prompt_versions={"solver": cfg.prompt_version, "verifier": cfg.verifier_version},
               benchmark=q.source or "live", item_id=q.id, split="live")
    item = {"item_id": q.id, "task": q.question, "task_type": q.task_type}
    if q.options:
        item["options"] = q.options
    if q.public_tests:
        item["public_tests"] = q.public_tests
    SHARE.start(run_id)
    interrupted = False
    try:
        await system.answer(item, route_dict(q.task_type), cfg, tr)
    except asyncio.CancelledError:
        interrupted = True
        raise
    except Exception as e:  # noqa: BLE001 - as smalltest: keep the question with its error instead of failing the call
        tr.error_stage = "timeout_or_oom" if "Timeout" in type(e).__name__ else "format_parse_failure"
        tr.models.append({"name": "error", "quant": "-", "samples": [{"text": f"ERROR {type(e).__name__}: {e}"[:500],
                          "final_answer": None, "confidence": None, "tokens_in": 0, "tokens_out": 0, "latency_s": 0}]})
    finally:
        share = SHARE.stop(run_id)
        d = tr.finish()
        rec = trace_row.row(d, route=q.route, source=q.source, model_calls=calls["n"], run_id=run_id, ts=ts,
                            model=SERVED, gpu_share_seconds=share, usd_per_hour=usd_per_hour(), step=q.step,
                            parent_run_id=q.parent_run_id, instance_type=INSTANCE_TYPE, gpu_profile=GPU_PROFILE,
                            flotilla_ref=FLOTILLA_REF, interrupted=interrupted)
        append("traces", rec)
        append("full", {"run_id": run_id, "route": q.route, "trace": d})
    return rec


@app.post("/label")
def label(x: LabelIn):
    append("labels", {**x.model_dump(), "ts": round(time.time(), 3)})
    return {"ok": True}
