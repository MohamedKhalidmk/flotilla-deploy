"""A vLLM-shaped fake for the route API tests: /v1/models, and /v1/chat/completions that calls the named tool when
tool_choice names one (python_exec prints CHECK PASS, others get a short input) and otherwise answers 42."""
import json
import time

from fastapi import FastAPI

app = FastAPI()
CALLS = []


@app.get("/health")
def health():
    return {"ok": True}


@app.get("/v1/models")
def models():
    return {"object": "list", "data": [{"id": "qwen_w4a16", "object": "model", "created": 0, "owned_by": "fake"}]}


@app.post("/v1/chat/completions")
def chat(body: dict):
    CALLS.append(body)
    tc = body.get("tool_choice")
    usage = {"prompt_tokens": 100, "completion_tokens": 20, "total_tokens": 120}
    msg = {"role": "assistant", "content": 'Done. {"final_answer": "42", "confidence": 0.9}'}
    finish = "stop"
    if isinstance(tc, dict):
        name = tc["function"]["name"]
        arg = "print('CHECK PASS')" if name == "python_exec" else "42"
        msg = {"role": "assistant", "content": "", "tool_calls": [{"id": f"call_{len(CALLS)}", "type": "function",
               "function": {"name": name, "arguments": json.dumps({"input": arg})}}]}
        finish = "tool_calls"
    return {"id": f"fake-{len(CALLS)}", "object": "chat.completion", "created": int(time.time()),
            "model": body.get("model"), "choices": [{"index": 0, "finish_reason": finish, "message": msg}],
            "usage": usage}
