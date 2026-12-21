#!/usr/bin/env python3
"""Spot interruption watch: every 5 s reads the instance-action notice (IMDSv2). On a notice (two minutes before the
stop): marks /data/state/draining so the route API takes no new question, and syncs /data to S3. The persistent spot
request starts the instance again when capacity is back; flotilla-boot clears the mark and every service comes up."""
import subprocess
import time
import urllib.error
import urllib.request
from pathlib import Path


def notice() -> str | None:
    tok = urllib.request.urlopen(urllib.request.Request("http://169.254.169.254/latest/api/token", method="PUT",
                                 headers={"X-aws-ec2-metadata-token-ttl-seconds": "60"}), timeout=2).read().decode()
    try:
        return urllib.request.urlopen(urllib.request.Request(
            "http://169.254.169.254/latest/meta-data/spot/instance-action",
            headers={"X-aws-ec2-metadata-token": tok}), timeout=2).read().decode()
    except urllib.error.HTTPError as e:
        if e.code == 404:   # no notice
            return None
        raise


while True:
    try:
        n = notice()
    except Exception:  # noqa: BLE001
        n = None
    if n:
        Path("/data/state").mkdir(parents=True, exist_ok=True)
        Path("/data/state/draining").touch()
        Path("/data/state/spot_notice.json").write_text(n)
        subprocess.run(["systemctl", "start", "flotilla-sync.service"], timeout=110)
        time.sleep(150)
    time.sleep(5)
