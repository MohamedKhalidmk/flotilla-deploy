"""Trace rows synced from S3 (traces/s3/<instance>/traces/traces-*.jsonl) as one parquet, with the learner's grades
(labels/labels-*.jsonl, by run_id) filled into `correct`. Columns: aws/instance/route_api/trace_row.ROW_FIELDS.

    python3 tools/traces_to_parquet.py traces/s3 traces/live_route_traces.parquet"""
import json
import sys
from pathlib import Path

import pyarrow as pa
import pyarrow.parquet as pq

src, dst = Path(sys.argv[1]), Path(sys.argv[2])
rows = [json.loads(l) for f in sorted(src.glob("*/traces/traces-*.jsonl")) for l in open(f) if l.strip()]
labels = {}
for f in sorted(src.glob("*/labels/labels-*.jsonl")):
    for l in open(f):
        if l.strip():
            x = json.loads(l)
            labels[x["run_id"]] = bool(x["correct"])
for r in rows:
    if r["run_id"] in labels:
        r["correct"] = labels[r["run_id"]]
dst.parent.mkdir(parents=True, exist_ok=True)
pq.write_table(pa.Table.from_pylist(rows), dst, compression="zstd")
print(f"{len(rows)} rows ({sum(r['run_id'] in labels for r in rows)} graded) -> {dst}")
