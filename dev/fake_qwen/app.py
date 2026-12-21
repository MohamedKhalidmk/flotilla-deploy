"""A stand-in for vLLM serving Qwen: same paths, reply shape and metric names, always the answer 42. DELAY_S makes it
slow enough for load tests, SLOW_S makes one answer in ten take that long, and a wrong model name gets vLLM's 404."""
import asyncio
import os
import time

from fastapi import FastAPI
from fastapi.responses import JSONResponse, PlainTextResponse

MODEL, DELAY = os.environ.get("QWEN_MODEL", "qwen"), float(os.environ.get("DELAY_S", "0"))
SLOW = float(os.environ.get("SLOW_S", "0"))
app = FastAPI()
n = {"running": 0, "done": 0, "tokens": 0, "seconds": 0.0}

@app.get("/health")
def health():
    return {"ok": True}

@app.get("/v1/models")   # vLLM lists its served model here; readiness checks call it
def models():
    return {"object": "list", "data": [{"id": MODEL, "object": "model"}]}

@app.post("/v1/chat/completions")   # the same address vLLM answers on
async def chat(body: dict):
    if body.get("model") != MODEL:
        return JSONResponse({"error": {"message": f"The model `{body.get('model')}` does not exist.", "code": 404}}, 404)
    t0 = time.time()
    n["running"] += 1
    try:
        await asyncio.sleep(SLOW if SLOW and (n["done"] + n["running"]) % 10 == 0 else DELAY)
    finally:
        n["running"] -= 1
    n["done"] += 1; n["tokens"] += 12; n["seconds"] += time.time() - t0
    words = len(str(body["messages"][-1]["content"]).split())
    text = 'Thinking... {"final_answer": "42", "confidence": 0.9}'
    return {
        "id": "fake-1", "object": "chat.completion", "created": 0, "model": MODEL,
        "choices": [{"index": 0, "finish_reason": "stop", "message": {"role": "assistant", "content": text}}],
        "usage": {"prompt_tokens": words, "completion_tokens": 12, "total_tokens": words + 12},
    }

@app.get("/metrics")
def metrics():
    lab = f'{{model_name="{MODEL}"}}'
    return PlainTextResponse(
        f"vllm:num_requests_running{lab} {n['running']}\nvllm:num_requests_waiting{lab} 0\n"
        f"vllm:generation_tokens_total{lab} {n['tokens']}\nvllm:e2e_request_latency_seconds_sum{lab} {n['seconds']}\n"
        f"vllm:e2e_request_latency_seconds_count{lab} {n['done']}\n")
