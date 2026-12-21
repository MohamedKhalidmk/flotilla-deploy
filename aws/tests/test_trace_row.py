"""trace_row.row: field names and order as regular_route_traces.parquet, sums and flags from a finished trace."""
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "instance" / "route_api"))
import trace_row  # noqa: E402

REGULAR = ["id", "route", "source", "task_type", "tokens_in", "tokens_out", "model_calls", "calls", "tool_calls",
           "hit_length", "wall_seconds", "correct", "correct_grader1", "verifier_verdict", "error_stage", "samples",
           "sample_latency_s", "verifier_attempts"]   # build_regular_route_traces.py, in its order


def trace(**kw):
    d = {"item_id": "q1", "router": {"task_type": "math"}, "call_log": [{"finish_reason": "stop"}, {"finish_reason": "length"}],
         "tools": [{"name": "python_exec"}], "models": [
             {"name": "qwen_w4a16", "samples": [{"tokens_in": 100, "tokens_out": 400, "latency_s": 2.0},
                                                {"tokens_in": 100, "tokens_out": 600, "latency_s": 3.0}]},
             {"name": "qwen_w4a16:retry", "samples": [{"tokens_in": 50, "tokens_out": 10, "latency_s": 1.0}]}],
         "verifier": {"verdict": "accept", "attempts": [{"verdict": "reject"}, {"verdict": "accept"}]},
         "self_check": [], "final_answer": "7", "wall_seconds": 10.0}
    d.update(kw)
    return d


def test_fields_match_regular_route_traces():
    assert trace_row.REGULAR_FIELDS == REGULAR
    assert trace_row.ROW_FIELDS[:len(REGULAR)] == REGULAR


def test_row_values():
    r = trace_row.row(trace(), route="vote", source="math", model_calls=3, run_id="r1", ts=1.0, model="qwen_w4a16",
                      gpu_share_seconds=3600, usd_per_hour=0.5)
    assert (r["tokens_in"], r["tokens_out"], r["calls"], r["tool_calls"], r["samples"]) == (250, 1010, 2, 1, 2)
    assert r["hit_length"] is True and r["verifier_attempts"] == 2 and r["verifier_verdict"] == "accept"
    assert r["sample_latency_s"] == [2.0, 3.0] and r["shared_cost_usd"] == 0.5 and r["tokens_per_s"] == 101.0
    assert r["error_stage"] is None and r["correct"] is None and r["self_check_failed"] is None


def test_live_error_stage():
    r = trace_row.row(trace(final_answer=None), route="deep", source=None, model_calls=1, run_id="r", ts=0,
                      model="m", gpu_share_seconds=0, usd_per_hour=0)
    assert r["error_stage"] == "token_cap"
    t = trace(final_answer=None, call_log=[{"finish_reason": "stop"}])
    assert trace_row.live_error_stage(t) == "format_parse_failure"


def test_self_check_flags():
    sc = [{"passed": False, "revised": "8"}, {"passed": True, "revised": None}]
    r = trace_row.row(trace(self_check=sc, final_answer="8"), route="self_check", source=None, model_calls=4,
                      run_id="r", ts=0, model="m", gpu_share_seconds=0, usd_per_hour=0)
    assert r["self_check_rounds"] == 2 and r["self_check_failed"] is True and r["self_check_revised"] is False
