"""The budget guard without AWS: it stops the instance when the shared spend ledger (Flotilla flotilla/rl/spend.py)
says the stage's limit is reached, keeps the smoke cap when the stage cannot be read, and stops the instance when the
check itself keeps failing. One test runs the real spend.sh and spend.py on a ledger file."""
import importlib
import json
import os
import subprocess
import sys
import time
from pathlib import Path

import pytest

HERE = Path(__file__).resolve().parent
INSTANCE = HERE.parent / "instance"
CANDIDATES = [os.environ.get("FLOTILLA_DIR", ""), str(HERE.parents[2] / "Flotilla"), str(Path.home() / "flotilla-restructure")]
FLOTILLA = next((c for c in CANDIDATES if c and (Path(c) / "flotilla/rl/spend.py").exists()), None)


class Stop(Exception):
    pass


@pytest.fixture
def env(tmp_path, monkeypatch):
    e = tmp_path / "env"
    e.write_text(f"REGION=us-east-1\nBUCKET=b\nOD_USD_HOUR=1.861\nCREDIT_USD=197\nLIVE_LIMIT_USD=167.45\n"
                 f"SMOKE_LIMIT_USD=4.5\nROOT_GB=150\nSTAGE_PARAM=/flotilla-live/stage\nDATA={tmp_path}/data\n")
    monkeypatch.setenv("FLOTILLA_ENV", str(e))
    return tmp_path


@pytest.fixture
def guard(env, monkeypatch):
    sys.path.insert(0, str(INSTANCE))
    import guard as g
    g = importlib.reload(g)
    st = {"stage": "smoke", "spent": 0.0, "stopped": [], "fail": False, "limits": [], "n": 0, "max": 3}

    def check(limit):
        st["limits"].append(limit)
        if st["fail"]:
            raise RuntimeError("spend check exited 1: no module named flotilla")
        return st["spent"] >= limit, {"spent_usd": st["spent"], "running_hours": 1.0}

    def sleep(_):
        st["n"] += 1
        if st["n"] >= st["max"]:
            raise Stop

    monkeypatch.setattr(g, "check", check)
    monkeypatch.setattr(g, "stage", lambda: st["stage"])
    monkeypatch.setattr(g, "aws", lambda *a: "")
    monkeypatch.setattr(g, "stop_self", lambda reason: st["stopped"].append(reason))
    monkeypatch.setattr(g.time, "sleep", sleep)
    return g, st


def run(g, st, ticks):
    st.update(n=0, max=ticks)
    try:
        g.main()
    except Stop:
        pass


def test_limits_by_stage(guard):
    g, _ = guard
    assert (g.limit_for("smoke"), g.limit_for("live"), g.limit_for("final"), g.limit_for("odd")) == (4.5, 167.45, 194.0, 4.5)


def test_under_the_limit_keeps_running(guard):
    g, st = guard
    st["spent"] = 4.0
    run(g, st, 3)
    assert not st["stopped"] and set(st["limits"]) == {4.5}
    s = json.loads(g.SPEND.read_text())
    assert s["budget_spent_usd"] == 4.0 and s["budget_limit_usd"] == 4.5 and s["stage"] == "smoke"
    assert json.loads(g.PRICE.read_text())["usd_per_hour"] == 1.861


def test_stops_at_the_smoke_cap_then_live_allows_more(guard):
    g, st = guard
    st["spent"] = 4.5
    run(g, st, 3)
    assert st["stopped"] and "limit 4.50 (stage smoke)" in st["stopped"][0]
    st["stopped"].clear()
    st["stage"] = "live"
    run(g, st, 3)
    assert not st["stopped"] and st["limits"][-1] == 167.45


def test_unreadable_stage_keeps_the_smoke_cap(guard):
    g, st = guard
    st["stage"], st["spent"] = None, 5.0
    run(g, st, 3)
    assert st["stopped"] and json.loads(g.SPEND.read_text())["stage"] == "smoke"


def test_failing_check_stops_the_instance(guard):
    g, st = guard
    st["fail"] = True
    run(g, st, 20)
    assert st["stopped"] and "failed 5 times" in st["stopped"][0]


@pytest.mark.skipif(FLOTILLA is None, reason="no Flotilla checkout with flotilla/rl/spend.py")
def test_real_spend_check(env, monkeypatch):
    """spend.sh and spend.py as on the instance: 2 running hours at $1.861 plus a day of disk is over $3.72, under $4.50."""
    monkeypatch.setenv("FLOTILLA_DIR", FLOTILLA)
    led = env / "data/rl/spend.json"
    led.parent.mkdir(parents=True)
    now = time.time()
    led.write_text(json.dumps({"created": now - 86400, "running_seconds": 7200.0, "last_tick": now - 30, "ticks": 120}))
    sys.path.insert(0, str(INSTANCE))
    import guard as g
    g = importlib.reload(g)
    monkeypatch.setattr(g, "SPEND_SH", str(INSTANCE / "spend.sh"))
    over, s = g.check(4.5)
    assert not over and 3.72 < s["spent_usd"] < 4.5 and s["usd_per_hour"] == 1.861
    assert abs(s["disk_usd"] - 150 * 0.08 * 12 / 365) < 0.01
    over, s = g.check(3.72)
    assert over
    r = subprocess.run([str(INSTANCE / "spend.sh"), "show"], capture_output=True, text=True)
    assert r.returncode == 0 and json.loads(r.stdout)["running_hours"] > 2.0
