# Player benchmark (VLC vs mpv)

Plays the same files on Marquee's VLC and mpv adapters in the tvOS Simulator and measures them the same way. Everything runs locally:

```text
Simulator app (DEBUG harness) ──► proxy.py :5300 ──► local AList :5299 ──► $BENCH_DIR/media
           ▲  plan / results ───────────┘
```

- **The proxy** counts response bytes and Range requests per phase, so traffic is measured outside both players. It can also throttle (shared token bucket) and add latency.
- **The harness** (`AListTV/App/PlayerBenchmark.swift`, DEBUG only) runs each plan entry on a fresh adapter:
  1. Startup: play until the engine's clock has run 0.5 s.
  2. 15 s of steady playback: CPU (`getrusage`), peak `phys_footprint`, dropped frames, and stalls (wall time minus media time).
  3. Seeks to 180, 200, 60 and 330 s. Each seek is timed until the clock has run 0.5 s past the target.

## Run

```sh
export BENCH_DIR=$TMPDIR/marquee-player-benchmark
scripts/player-benchmark/make-media.sh "$BENCH_DIR/media"   # 6-min 1080p24 MP4/MKV test files (ffmpeg)
scripts/player-benchmark/setup-alist.sh                     # builds alist/, starts AList + proxy
# Build the app for the Simulator through the VLCKit/MPVKit override workspace (see AGENTS.md), then:
SIM=<tvOS simulator UDID> APP=<DerivedData>/Build/Products/Debug-appletvsimulator/AListTV.app \
  scripts/player-benchmark/run-all.sh 2 vlc,mpv,mpv-lean
```

`run-all.sh` runs three network profiles: `lan` (unthrottled loopback), `wifi` (40 Mbit/s, 20 ms) and `constrained` (15 Mbit/s, 60 ms). It writes `results-<profile>.jsonl` and `summary.md` to `$BENCH_DIR`.

`mpv-lean` is the mpv adapter with a 32 MiB/8 MiB demuxer cache instead of the shipped 150 MiB/50 MiB, to separate cache policy from the engine.

## Caveats

- The Simulator decodes on the Mac. mpv's VideoToolbox hwaccel fails there and it decodes in software, so CPU and dropped-frame figures say little about an Apple TV. Startup, seek and traffic figures carry over better.
- VLC buffers by `:network-caching=3000` and mpv by its demuxer cache. Both are Marquee's settings, not the engines' defaults.
