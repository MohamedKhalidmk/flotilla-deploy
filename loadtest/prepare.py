#!/usr/bin/env python3
"""Make the two question sets from public data the router was not trained on. Needs pandas and pyarrow.
    python3 loadtest/prepare.py            writes loadtest/questions.json and loadtest/accuracy.json (both gitignored)
Sources: GSM8K-Platinum (math), IFEval (instruction), MMLU-Pro biology, chemistry and physics (science, multiple
choice). The router's own data came from other sets (DeepScaleR, APPS, RLVR-IFeval, SciQ, ARC). The two files share no
question. A fixed seed picks the same questions every time."""
import json
import sys
from pathlib import Path

import pandas as pd

HF = "hf://datasets/"
SETS = {"math": ("madrylab/gsm8k-platinum", "main/test-00000-of-00001.parquet"),
        "instruction": ("google/IFEval", "ifeval_input_data.jsonl"),
        "science_mc": ("TIGER-Lab/MMLU-Pro", "data/test-00000-of-00001.parquet")}
LOAD, ACC = {"math": 120, "instruction": 40, "science_mc": 40}, 20      # the load mix: 60% math, 20%, 20%


def read(task: str) -> pd.DataFrame:
    repo, name = SETS[task]
    cached = sorted(Path.home().glob(f".cache/huggingface/hub/datasets--{repo.replace('/', '--')}/snapshots/*/{name}"))
    path = str(cached[-1]) if cached else HF + f"{repo}/{name}"
    d = pd.read_json(path, lines=True) if name.endswith("jsonl") else pd.read_parquet(path)
    return d[d.category.isin(["biology", "chemistry", "physics"])] if task == "science_mc" else d


def row(task: str, r) -> dict:
    if task == "math":
        return {"question": r.question, "gold": r.answer.split("####")[-1].strip().replace(",", "")}
    if task == "instruction":
        return {"question": r.prompt, "gold": {"ids": list(r.instruction_id_list), "kwargs": list(r.kwargs)}}
    opts = list(r.options)
    text = r.question + "\n\n" + "\n".join(f"{chr(65 + i)}. {o}" for i, o in enumerate(opts))
    return {"question": text, "options": opts, "gold": r.answer}


load, acc = [], []
for task in SETS:
    d = read(task).sample(LOAD[task] + ACC, random_state=20261221)
    rows = [{"task_type": task, **row(task, r)} for r in d.itertuples()]
    acc += rows[:ACC]
    load += [{k: v for k, v in r.items() if k != "gold"} for r in rows[ACC:]]
load = pd.Series(load).sample(frac=1, random_state=1).tolist()
out = Path(__file__).parent
bad = [r for r in load + acc if "gpqa" in json.dumps(r).lower()]
assert not bad
(out / "questions.json").write_text(json.dumps(load))
(out / "accuracy.json").write_text(json.dumps(acc))
print(f"load {len(load)}, accuracy {len(acc)}", file=sys.stderr)
