"""A made-up router policy for the end-to-end test: fast first, deep when the first answer looks doubtful (about half
the time). Runs inside the real API image (API_TAG); the stand-in makes its own."""
import sys

import joblib
import numpy as np

from service.router import add_router_dir

add_router_dir()
from flotilla.rl.policy import Policy  # noqa: E402

R = ["fast", "tools", "deep", "vote", "forced_code", "forced_rules", "self_check"]
rng, pol = np.random.default_rng(0), Policy(R, lam=1.1e-5, cost_unit="tokens")
X = rng.normal(size=(200, 384))
X /= np.linalg.norm(X, axis=1, keepdims=True)
for r in R:
    good = {"fast": 0.7, "deep": 0.65}.get(r, 0.1)
    pol.data[r] = [(x, bool(rng.random() < good), 100.0, False, "math") for x in X]
pol.flip_data = [(pol.flip_features(x, "fast", {"tokens_out": 12, "tokens_in": 30}), bool(rng.random() < 0.6), False, "math", "fast") for x in X]
pol.fit()
pol.data, pol.flip_data = {r: [] for r in R}, []
joblib.dump({"policy": pol}, sys.argv[1], compress=3)
