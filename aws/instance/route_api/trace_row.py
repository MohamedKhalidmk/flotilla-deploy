"""One finished Flotilla trace as one log row, with the field names of regular_route_traces.parquet
(Flotilla experiments/test-04-strategy-router/runs/run-03/graded_v2/build_regular_route_traces.py), the learner's
signals (flotilla/rl/env.py SIGNALS, computed as scripts/colab/overlap_check.py does) and what the live run adds:
the final answer, the model, cost and timing. Pure functions, so they are tested without a GPU."""
from __future__ import annotations

# regular_route_traces.parquet columns, in its order.
REGULAR_FIELDS = ["id", "route", "source", "task_type", "tokens_in", "tokens_out", "model_calls", "calls", "tool_calls",
                  "hit_length", "wall_seconds", "correct", "correct_grader1", "verifier_verdict", "error_stage",
                  "samples", "sample_latency_s", "verifier_attempts"]
SIGNAL_FIELDS = ["self_check_rounds", "self_check_failed", "self_check_revised"]
LIVE_FIELDS = ["final_answer", "model", "run_id", "ts", "step", "parent_run_id", "gpu_share_seconds", "usd_per_hour",
               "shared_cost_usd", "tokens_per_s", "instance_type", "gpu_profile", "flotilla_ref", "interrupted"]
ROW_FIELDS = REGULAR_FIELDS + SIGNAL_FIELDS + LIVE_FIELDS


def solver_samples(d: dict) -> list[dict]:
    """Solver samples only: the retry, LLM check, rule listing and self-check are logged as name:role."""
    return [s for m in d.get("models", []) if ":" not in m["name"] for s in m["samples"]]


def live_error_stage(d: dict) -> str | None:
    """The stages a live run can tag without gold (flotilla/core/scoring.LIVE_STAGES); None when it needs the grade."""
    if d.get("error_stage") in ("timeout_or_oom", "token_cap", "format_parse_failure"):
        return d["error_stage"]
    if d.get("final_answer") in (None, "None", ""):
        if any(c.get("finish_reason") == "length" for c in d.get("call_log") or []):
            return "token_cap"
        return "format_parse_failure"
    return None


def row(d: dict, *, route: str, source: str | None, model_calls: int, run_id: str, ts: float, model: str,
        gpu_share_seconds: float, usd_per_hour: float, step: int = 1, parent_run_id: str | None = None,
        instance_type: str = "", gpu_profile: str = "", flotilla_ref: str = "", interrupted: bool = False) -> dict:
    """d: Trace.finish() of one question on one route. model_calls: model API calls counted by the after_call hook
    (every call: answer, tool rounds, rule listing, self-check, retry); calls: entries in the call log."""
    every = [s for m in d.get("models", []) for s in m["samples"]]
    solver = solver_samples(d)
    tokens_in = sum(int(s.get("tokens_in") or 0) for s in every)
    tokens_out = sum(int(s.get("tokens_out") or 0) for s in every)
    ver = d.get("verifier") or {}
    attempts = ver.get("attempts")
    sc = d.get("self_check") or []
    ans = str(d.get("final_answer") or "").strip()
    wall = float(d.get("wall_seconds") or 0.0)
    r = {
        "id": d["item_id"], "route": route, "source": source, "task_type": (d.get("router") or {}).get("task_type"),
        "tokens_in": tokens_in, "tokens_out": tokens_out, "model_calls": int(model_calls),
        "calls": len(d.get("call_log") or []), "tool_calls": len(d.get("tools") or []),
        "hit_length": any(c.get("finish_reason") == "length" for c in d.get("call_log") or []),
        "wall_seconds": round(wall, 3),
        "correct": None, "correct_grader1": None,  # graded by the learner (POST /label writes it back)
        "verifier_verdict": ver.get("verdict"), "error_stage": live_error_stage(d),
        "samples": len(solver), "sample_latency_s": [float(s.get("latency_s") or 0) for s in solver],
        "verifier_attempts": len(attempts) if attempts is not None else None,
        "self_check_rounds": len(sc),
        "self_check_failed": any(x.get("passed") is False for x in sc) if sc else None,
        "self_check_revised": any(x.get("revised") is not None and str(x["revised"]).strip() != ans for x in sc)
        if sc else None,
        "final_answer": d.get("final_answer"), "model": model, "run_id": run_id, "ts": round(ts, 3), "step": step,
        "parent_run_id": parent_run_id, "gpu_share_seconds": round(gpu_share_seconds, 3),
        "usd_per_hour": usd_per_hour, "shared_cost_usd": round(gpu_share_seconds * usd_per_hour / 3600, 6),
        "tokens_per_s": round(tokens_out / wall, 2) if wall > 0 else None,
        "instance_type": instance_type, "gpu_profile": gpu_profile, "flotilla_ref": flotilla_ref,
        "interrupted": interrupted,
    }
    assert list(r) == ROW_FIELDS
    return r
