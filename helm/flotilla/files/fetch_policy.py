"""Download the router policy the registry's alias points at, check its hash, write it and its version to /policy."""
import hashlib
import json
import os
import time
import urllib.parse
import urllib.request

URL, MODEL, ALIAS = os.environ["MLFLOW_URL"], os.environ["MODEL"], os.environ["ALIAS"]


def get(path: str) -> bytes:
    for i in range(20):                      # the registry may still be starting
        try:
            with urllib.request.urlopen(URL + path, timeout=30) as r:
                return r.read()
        except OSError as e:
            if i == 19:
                raise
            print("retrying:", e, flush=True)
            time.sleep(3)


q = urllib.parse.urlencode({"name": MODEL, "alias": ALIAS})
mv = json.loads(get(f"/api/2.0/mlflow/registered-models/alias?{q}"))["model_version"]
tags = {t["key"]: t["value"] for t in mv.get("tags", [])}
blob = get("/api/2.0/mlflow-artifacts/artifacts/" + mv["source"].split(":/", 1)[1].lstrip("/") + "/policy.joblib")
if hashlib.sha256(blob).hexdigest() != tags["sha256"]:
    raise SystemExit("the policy file does not match its registered hash")
with open("/policy/policy.joblib", "wb") as f:
    f.write(blob)
with open("/policy/version", "w") as f:
    f.write(f"{MODEL}-v{mv['version']}")
print(f"{MODEL} version {mv['version']} ({ALIAS}), {len(blob)} bytes, hash checked")
