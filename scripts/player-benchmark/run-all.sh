#!/bin/bash
# Runs every network profile in the tvOS Simulator, one app launch per profile.
# usage: SIM=<udid> APP=<path to Debug-appletvsimulator/AListTV.app> BENCH_DIR=… run-all.sh [repeats] [variants]
set -uo pipefail
: "${BENCH_DIR:?}" "${SIM:?simulator UDID}" "${APP:?built AListTV.app}"
HERE=$(cd "$(dirname "$0")" && pwd)
REPEATS=${1:-2}
VARIANTS=${2:-vlc,mpv,mpv-lean}
FILES=h264-faststart.mp4,h264-moov-end.mp4,h264.mkv,hevc-ac3.mkv,hevc.mp4
xcrun simctl install "$SIM" "$APP"
for profile in "lan 0 0" "wifi 40 20" "constrained 15 60"; do
  set -- $profile
  python3 -I "$HERE/make-plan.py" "$BENCH_DIR/plan.json" "$VARIANTS" "$FILES" "$REPEATS" "$2" "$3" 15
  rm -f "$BENCH_DIR/results.jsonl"
  xcrun simctl launch --terminate-running-process "$SIM" com.kuroega.marquee -player-benchmark http://127.0.0.1:5300/__bench >/dev/null
  start=$(date +%s)
  until grep -q '"done"' "$BENCH_DIR/results.jsonl" 2>/dev/null; do
    sleep 10
    if [ $(( $(date +%s) - start )) -gt 3600 ]; then echo "timeout in $1"; break; fi
  done
  cp "$BENCH_DIR/results.jsonl" "$BENCH_DIR/results-$1.jsonl"
  echo "$1: $(grep -c engine "$BENCH_DIR/results-$1.jsonl") runs in $(( $(date +%s) - start )) s"
done
xcrun simctl terminate "$SIM" com.kuroega.marquee
curl -s 'http://127.0.0.1:5300/__bench/config?rate_mbps=0&latency_ms=0' >/dev/null
python3 -I "$HERE/analyze.py" "$BENCH_DIR"
