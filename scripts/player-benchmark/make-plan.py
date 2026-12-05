#!/usr/bin/env python3
"""Writes plan.json for the in-app player benchmark.

usage: make-plan.py <out> <engines comma list> <files comma list> <repeats> [rate_mbps] [latency_ms] [steady_seconds]
Media URLs are AList signed /p/ links rewritten to go through the measuring
proxy on :5300. Runs alternate engines so drift in machine load hits both. Reads the AList
admin token from $BENCH_DIR/alist-token.txt (written by setup-alist.sh).
"""
import json
import os
import sys
import urllib.request

HERE = os.environ.get("BENCH_DIR") or sys.exit("set BENCH_DIR")
out, engines, files, repeats = sys.argv[1], sys.argv[2].split(","), sys.argv[3].split(","), int(sys.argv[4])
rate = float(sys.argv[5]) if len(sys.argv) > 5 else 0
latency = float(sys.argv[6]) if len(sys.argv) > 6 else 0
steady = float(sys.argv[7]) if len(sys.argv) > 7 else 20
token = open(HERE + "/alist-token.txt").read().strip()


def raw_url(path):
    req = urllib.request.Request(
        "http://127.0.0.1:5299/api/fs/get",
        data=json.dumps({"path": path}).encode(),
        headers={"Content-Type": "application/json", "Authorization": token},
    )
    url = json.load(urllib.request.urlopen(req))["data"]["raw_url"]
    return url.replace("127.0.0.1:5299", "127.0.0.1:5300")


runs = []
for r in range(repeats):
    for name in files:
        url = raw_url("/bench/" + name)
        order = engines if r % 2 == 0 else list(reversed(engines))
        for engine in order:
            variant = engine
            options = None
            if engine == "mpv-150":
                engine, options = "mpv", {"demuxer-max-bytes": "150MiB", "demuxer-max-back-bytes": "50MiB"}
            runs.append({
                "name": name, "engine": engine, "variant": variant, "mpvOptions": options, "url": url,
                # forward far, forward near, backward, near the end
                "seeks": [180.0, 200.0, 60.0, 330.0],
                "steadySeconds": steady, "rateMbps": rate, "latencyMs": latency,
            })
json.dump({"runs": runs}, open(out, "w"), indent=1)
print(f"{len(runs)} runs -> {out}")
