#!/usr/bin/env python3
"""Summarises player benchmark results.

usage: analyze.py <bench dir>   (reads results-<profile>.jsonl, writes summary.md and summary.json)

Per profile, file and variant it reports medians over the repeats:
startup and seek latency, bytes read for startup and per seek, steady CPU,
peak memory and stalls. Seek latency is the mean of a run's seeks.
"""
import json
import os
import statistics
import sys
from collections import defaultdict

bench = sys.argv[1]
profiles = [p for p in ("lan", "wifi", "constrained") if os.path.exists(os.path.join(bench, f"results-{p}.jsonl"))]
MB = 1_048_576


def median(values):
    values = [v for v in values if v is not None]
    return statistics.median(values) if values else None


summary = {}
lines = ["# Player benchmark summary", ""]
for profile in profiles:
    groups = defaultdict(list)
    for line in open(os.path.join(bench, f"results-{profile}.jsonl")):
        row = json.loads(line)
        if "engine" in row:
            groups[(row["name"], row["variant"])].append(row)
    rows = []
    for (name, variant), runs in sorted(groups.items()):
        ok = [r for r in runs if "error" not in r]
        seeks = [s for r in ok for s in r.get("seeks", [])]
        failed_seeks = sum(1 for s in seeks if "seconds" not in s)
        rows.append({
            "file": name, "variant": variant, "runs": len(runs), "failedRuns": len(runs) - len(ok),
            "startupS": median([r.get("startupSeconds") for r in ok]),
            "seekS": median([statistics.mean([s["seconds"] for s in r["seeks"] if "seconds" in s]) for r in ok if any("seconds" in s for s in r["seeks"])]),
            "seekMaxS": max((s["seconds"] for s in seeks if "seconds" in s), default=None),
            "failedSeeks": failed_seeks,
            "startupMB": median([r.get("startupBytes", 0) / MB for r in ok]),
            "seekMB": median([statistics.mean([s["bytes"] for s in r["seeks"]]) / MB for r in ok if r.get("seeks")]),
            "cpu": median([r.get("steadyCPUPercent") for r in ok]),
            "peakMemMB": median([r.get("peakMemoryMB") for r in ok]),
            "stallS": median([r.get("steadyStallSeconds") for r in ok]),
            "dropped": median([r.get("steadyDroppedFrames") for r in ok]),
            "errors": sorted({r.get("error") or r.get("playerError") for r in runs if r.get("error") or r.get("playerError")}),
        })
    summary[profile] = rows
    lines += [f"## {profile}", "", "| file | player | startup s | seek s (max) | startup MB | MB/seek | CPU % | peak MB | stall s | dropped | notes |", "|---|---|---:|---:|---:|---:|---:|---:|---:|---:|---|"]

    def fmt(value, digits=2):
        return "—" if value is None else f"{value:.{digits}f}"

    for row in rows:
        notes = "; ".join(filter(None, [f"{row['failedRuns']} failed runs" if row["failedRuns"] else "", f"{row['failedSeeks']} seeks timed out" if row["failedSeeks"] else "", *row["errors"]]))
        lines.append(f"| {row['file']} | {row['variant']} | {fmt(row['startupS'])} | {fmt(row['seekS'])} ({fmt(row['seekMaxS'])}) | {fmt(row['startupMB'], 1)} | {fmt(row['seekMB'], 1)} | {fmt(row['cpu'], 0)} | {fmt(row['peakMemMB'], 0)} | {fmt(row['stallS'])} | {fmt(row['dropped'], 0)} | {notes} |")
    lines.append("")

json.dump(summary, open(os.path.join(bench, "summary.json"), "w"), indent=1)
open(os.path.join(bench, "summary.md"), "w").write("\n".join(lines) + "\n")
print("\n".join(lines))
