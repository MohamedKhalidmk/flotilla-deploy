"""The route API end to end against a fake vLLM: every route of router_7 answers, logs one row with the
regular_route_traces field names, and the GPU-time shares add up. Needs a Flotilla checkout (FLOTILLA_DIR, default
../Flotilla next to this repo, or ~/flotilla-restructure) and its requirements (fastapi, openai, pyarrow, sympy...)."""
import importlib
import json
import os
import socket
import sys
import threading
import time
from pathlib import Path

import pytest

HERE = Path(__file__).resolve().parent
API_DIR = HERE.parent / "instance" / "route_api"
CANDIDATES = [os.environ.get("FLOTILLA_DIR", ""), str(HERE.parents[2] / "Flotilla"), str(Path.home() / "flotilla-restructure")]
FLOTILLA = next((c for c in CANDIDATES if c and (Path(c) / "configs/route_sets/router_7.json").exists()), None)
pytestmark = pytest.mark.skipif(FLOTILLA is None, reason="no Flotilla checkout")


def free_port():
    with socket.socket() as s:
        s.bind(("127.0.0.1", 0))
        return s.getsockname()[1]


@pytest.fixture(scope="module")
def api(tmp_path_factory):
    import uvicorn
    sys.path[:0] = [str(HERE), str(API_DIR), FLOTILLA]
    import fake_vllm
    port = free_port()
    srv = uvicorn.Server(uvicorn.Config(fake_vllm.app, host="127.0.0.1", port=port, log_level="warning"))
    threading.Thread(target=srv.run, daemon=True).start()
    while not srv.started:
        time.sleep(0.05)
    data = tmp_path_factory.mktemp("data")
    (data / "guard").mkdir()
    (data / "guard/price.json").write_text(json.dumps({"usd_per_hour": 0.36}))
    os.environ.update(FLOTILLA_DIR=FLOTILLA, DATA=str(data), VLLM_URL=f"http://127.0.0.1:{port}/v1", OD_USD_HOUR="0.8048",
                      INSTANCE_TYPE="g6.xlarge", GPU_PROFILE="l4")
    import app as route_app
    importlib.reload(route_app)
    from fastapi.testclient import TestClient
    yield TestClient(route_app.app), data, fake_vllm
    srv.should_exit = True


def test_every_route_logs_a_row(api):
    client, data, fake = api
    import trace_row
    routes = client.get("/routes").json()["routes"]
    assert routes == ["fast", "tools", "deep", "vote", "forced_code", "forced_rules", "self_check"]
    assert client.get("/ready").status_code == 200
    for route in routes:
        r = client.post("/run", json={"id": "gsm8k-test-1", "question": "What is 6 times 7?", "task_type": "math",
                                      "route": route, "source": "gsm8k"})
        assert r.status_code == 200, r.text
        row = r.json()
        assert list(row) == trace_row.ROW_FIELDS
        assert row["route"] == route and row["final_answer"] == "42" and row["model"] == "qwen_w4a16"
        assert row["model_calls"] >= 1 and row["tokens_out"] >= 20 and row["verifier_verdict"] in ("accept", "reject")
        assert row["usd_per_hour"] == 0.36 and row["shared_cost_usd"] >= 0
        assert row["samples"] == (5 if route == "vote" else 1)
    rows = [json.loads(l) for f in (data / "traces").glob("traces-*.jsonl") for l in open(f)]
    full = [json.loads(l) for f in (data / "full").glob("full-*.jsonl") for l in open(f)]
    assert [x["route"] for x in rows] == routes and len(full) == 7
    by = {x["route"]: x for x in rows}
    assert by["forced_code"]["tool_calls"] >= 1 and by["forced_rules"]["tool_calls"] >= 1
    assert by["self_check"]["self_check_rounds"] >= 1
    first_calls = [c for c in fake.CALLS if isinstance(c.get("tool_choice"), dict)]
    assert {c["tool_choice"]["function"]["name"] for c in first_calls} >= {"python_exec", "constraint_check"}


def test_draining_and_label(api):
    client, data, _ = api
    (data / "state").mkdir(exist_ok=True)
    (data / "state/draining").touch()
    assert client.post("/run", json={"id": "x", "question": "q", "route": "fast"}).status_code == 503
    assert client.get("/inflight").json() == {"in_flight": 0, "draining": True}
    (data / "state/draining").unlink()
    assert client.post("/run", json={"id": "x", "question": "q", "route": "nope"}).status_code == 400
    assert client.post("/label", json={"run_id": "abc", "id": "x", "route": "fast", "correct": True}).json() == {"ok": True}
    assert list((data / "labels").glob("labels-*.jsonl"))


def test_share_adds_up(api):
    import app as route_app
    s = route_app.Share()
    s.start("a"); time.sleep(0.2); s.start("b"); time.sleep(0.2)
    a = s.stop("a"); time.sleep(0.1); b = s.stop("b")
    assert abs(a - 0.3) < 0.05 and abs(b - 0.2) < 0.05 and abs((a + b) - 0.5) < 0.05
