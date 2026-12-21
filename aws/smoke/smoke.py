"""Smoke test on the GPU instance: N questions through each of the 7 routes, timed and priced, against the same
questions' GPU times on Fir (H100): the forced-route pilot (forced_pilot_verdicts.jsonl: fast, tools, deep and the
three forced routes on 153 questions) and run-03 (run03_verdicts.jsonl: vote). Both files are in the public Flotilla
repo (ids and numbers only); the question texts and gold come from the private HF dataset flotilla-pool
(forced_pilot153.parquet), read with the token in this process's environment only.

Runs in the route API image, started by instance/run_smoke.sh (which then stops the instance):
    python /opt/smoke/smoke.py --n 10 [--routes fast deep ...] [--concurrency 4]
Each route's N questions are sent together (up to --concurrency at once), routes one after another, so a route's
batch time / N is the GPU time per question at that load. Prints a table and writes /data/smoke/<UTC>/report.json."""
import argparse
import asyncio
import collections
import json
import os
import random
import sys
import time
import urllib.request
from pathlib import Path

FLOTILLA = Path("/opt/flotilla")
G2 = FLOTILLA / "experiments/test-04-strategy-router/runs/run-03/graded_v2"
ROUTES = [r["route"] for r in json.loads((FLOTILLA / "configs/route_sets/router_7.json").read_text())["routes"]]
# Cheapest first (Fir tokens per question), vote last: if the spend cap stops the instance, the cheap routes are done.
ORDER = ["fast", "forced_rules", "tools", "self_check", "deep", "forced_code", "vote"]
ROUTES = [r for r in ORDER if r in ROUTES] + [r for r in ROUTES if r not in ORDER]
API = os.environ.get("API", "http://127.0.0.1:8000")


def pick(n: int, seed: int) -> list[str]:
    """n pilot ids, spread over task types (round robin over types, shuffled with the seed)."""
    by = collections.defaultdict(list)
    for l in open(G2 / "forced_pilot_verdicts.jsonl"):
        x = json.loads(l)
        if x["route"] == "fast":
            by[x["task_type"]].append(x["id"])
    rng = random.Random(seed)
    for v in by.values():
        rng.shuffle(v)
    out, types = [], sorted(by)
    while len(out) < n and any(by.values()):
        for t in types:
            if by[t] and len(out) < n:
                out.append(by[t].pop())
    return out


RUN03 = json.loads((G2 / "summary.json").read_text())
RUN03_GPU_S = {r: round(v["gpu_seconds_job"] / RUN03["questions"], 2) for r, v in RUN03["per_strategy"].items()
               if "gpu_seconds_job" in v}


def reference(ids: set[str]) -> dict:
    """(route, id) -> the Fir record (wall_seconds, tokens_out, correct)."""
    ref = {}
    for f, routes in ((G2 / "forced_pilot_verdicts.jsonl", None), (G2 / "run03_verdicts.jsonl", {"vote"})):
        for l in open(f):
            x = json.loads(l)
            if x["id"] in ids and (routes is None or x["route"] in routes):
                ref[(x["route"], x["id"])] = x
    return ref


def post(path: str, body: dict, timeout: float = 7200) -> dict:
    req = urllib.request.Request(API + path, json.dumps(body).encode(), {"Content-Type": "application/json"})
    with urllib.request.urlopen(req, timeout=timeout) as r:
        return json.loads(r.read())


def grader(rows: dict):
    """overlap_check.grade (run-03's grader) if it loads; code rows need the LiveCodeBench tests (graded if found)."""
    try:
        sys.path.insert(0, str(FLOTILLA / "scripts/colab"))
        import overlap_check as oc
        tests = None
        try:
            from huggingface_hub import hf_hub_download
            tests = oc.load_lcb_tests(hf_hub_download("mohamedkhaledmk7/flotilla-pool", "lcb_tests.jsonl.gz",
                                                      repo_type="dataset"), list(rows.values()))
        except Exception:  # noqa: BLE001
            pass

        def g(qid: str, ans):
            r = rows[qid]
            if r["task_type"] == "code" and not tests:
                return None
            return bool(oc.grade(r, ans, tests))
        return g
    except Exception as e:  # noqa: BLE001
        print(f"grader not loaded ({type(e).__name__}: {e}); accuracy not reported")
        return lambda qid, ans: None


async def run_route(route: str, ids: list[str], rows: dict, conc: int, partial: Path) -> tuple[list[dict], float]:
    """All of a route's questions at once (up to conc); each answer is appended to `partial` as it arrives, so a
    stop in the middle (the spend cap) keeps what finished."""
    sem = asyncio.Semaphore(conc)
    t0 = time.time()

    async def one(qid):
        async with sem:
            r = rows[qid]
            rec = await asyncio.to_thread(post, "/run", {"id": qid, "question": r["question"],
                                                         "task_type": r["task_type"], "route": route,
                                                         "source": r.get("source")})
            with open(partial, "a") as f:
                f.write(json.dumps({**rec, "t_done_s": round(time.time() - t0, 1)}, default=str) + "\n")
            return rec
    recs = await asyncio.gather(*[one(q) for q in ids])
    return list(recs), time.time() - t0


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--n", type=int, default=10)
    ap.add_argument("--routes", nargs="*", default=ROUTES)
    ap.add_argument("--concurrency", type=int, default=int(os.environ.get("CONCURRENCY", "4")))
    ap.add_argument("--seed", type=int, default=20261212)
    a = ap.parse_args()
    from huggingface_hub import hf_hub_download
    import pyarrow.parquet as pq
    ids = pick(a.n, a.seed)
    path = hf_hub_download("mohamedkhaledmk7/flotilla-pool", "forced_pilot153.parquet", repo_type="dataset")
    rows = {r["id"]: r for r in pq.read_table(path).to_pylist() if r["id"] in set(ids)}
    for r in rows.values():
        for k in ("options", "ground_truth"):
            if isinstance(r.get(k), str) and r[k]:
                r[k] = json.loads(r[k])
    assert set(rows) == set(ids), set(ids) - set(rows)
    grade = grader(rows)
    ref = reference(set(ids))
    out = Path("/data/smoke") / time.strftime("%Y%m%dT%H%M%SZ", time.gmtime())
    out.mkdir(parents=True, exist_ok=True)
    report = {"ids": ids, "concurrency": a.concurrency, "routes": {}}
    for route in a.routes:
        print(f"{route}: {len(ids)} questions at once ({time.strftime('%H:%M:%S', time.gmtime())} UTC)", flush=True)
        recs, batch_s = asyncio.run(run_route(route, ids, rows, a.concurrency, out / f"{route}.partial.jsonl"))
        for r in recs:
            r["correct_smoke"] = grade(r["id"], r["final_answer"])
        with open(out / f"{route}.jsonl", "w") as f:
            for r in recs:
                f.write(json.dumps(r, default=str) + "\n")
        n = len(recs)
        price = recs[0]["usd_per_hour"] if recs else 0
        fir = [ref[(route, r["id"])] for r in recs if (route, r["id"]) in ref]
        graded = [r["correct_smoke"] for r in recs if r["correct_smoke"] is not None]
        tok_out = sum(r["tokens_out"] for r in recs)
        s = {"n": n, "batch_seconds": round(batch_s, 1), "gpu_seconds_per_q": round(batch_s / n, 1),
             "mean_wall_seconds": round(sum(r["wall_seconds"] for r in recs) / n, 1),
             "tokens_out_per_q": round(tok_out / n), "tokens_per_s_aggregate": round(tok_out / batch_s, 1),
             "tokens_per_s_per_stream": round(sum(r["tokens_per_s"] or 0 for r in recs) / n, 1),
             "usd_per_hour": price, "usd_per_q": round(batch_s / n * price / 3600, 4),
             "usd_per_1000_q": round(batch_s / n * price / 3600 * 1000, 2),
             "hit_length": sum(r["hit_length"] for r in recs),
             "accuracy": round(sum(graded) / len(graded), 3) if graded else None, "graded": len(graded),
             "fir_mean_wall_seconds": round(sum(x["wall_seconds"] for x in fir) / len(fir), 1) if fir else None,
             "fir_tokens_out_per_q": round(sum(x["tokens_out"] for x in fir) / len(fir)) if fir else None,
             "fir_accuracy": round(sum(bool(x["correct"]) for x in fir) / len(fir), 3) if fir else None}
        s["wall_vs_fir"] = round(s["mean_wall_seconds"] / s["fir_mean_wall_seconds"], 2) if fir else None
        # run-03's amortized GPU seconds per question on an H100 (gpu_seconds_job / 1,450; about 18% high, as run.json
        # says, since 263 questions ran twice); only the run-03 routes have it
        s["run03_gpu_seconds_per_q"] = RUN03_GPU_S.get(route)
        report["routes"][route] = s
        print(f"{route:13s} {json.dumps(s)}", flush=True)
        (out / "report.json").write_text(json.dumps(report, indent=1))
    print(f"report: {out / 'report.json'}")


if __name__ == "__main__":
    main()
