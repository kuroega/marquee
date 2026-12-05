#!/bin/bash
# Generates 6-minute 1080p24 test files with noisy motion so encoders spend real bitrate.
set -euo pipefail
cd "$1"
SRC="testsrc2=s=1920x1080:r=24:d=360,noise=alls=14:allf=t+u,format=yuv420p"
AUD="sine=f=440:d=360,aformat=channel_layouts=stereo"
AUD6="sine=f=330:d=360,aformat=channel_layouts=5.1"
# H.264 ~8 Mbit/s, 4 s GOP, AAC stereo -> MP4 (faststart)
[ -f h264-faststart.mp4 ] || ffmpeg -hide_banner -loglevel error -y -f lavfi -i "$SRC" -f lavfi -i "$AUD" \
  -c:v libx264 -preset veryfast -b:v 8M -maxrate 10M -bufsize 16M -g 96 -keyint_min 96 -sc_threshold 0 \
  -c:a aac -b:a 192k -movflags +faststart h264-faststart.mp4
# Same streams, moov at the end (common for raw uploads)
[ -f h264-moov-end.mp4 ] || ffmpeg -hide_banner -loglevel error -y -i h264-faststart.mp4 -c copy h264-moov-end.mp4
# Same streams in Matroska with an SRT track
cat > subs.srt <<SRT
1
00:00:01,000 --> 00:00:05,000
Benchmark subtitle 字幕

2
00:03:00,000 --> 00:03:05,000
Middle subtitle
SRT
[ -f h264.mkv ] || ffmpeg -hide_banner -loglevel error -y -i h264-faststart.mp4 -i subs.srt -map 0 -map 1 -c copy -c:s srt h264.mkv
# HEVC 8-bit ~6 Mbit/s, 10 s GOP (remux-like), AC-3 5.1 -> MKV
[ -f hevc-ac3.mkv ] || ffmpeg -hide_banner -loglevel error -y -f lavfi -i "$SRC" -f lavfi -i "$AUD6" \
  -c:v hevc_videotoolbox -b:v 6M -tag:v hvc1 -g 240 -c:a ac3 -b:a 448k hevc-ac3.mkv
# HEVC MP4
[ -f hevc.mp4 ] || ffmpeg -hide_banner -loglevel error -y -i hevc-ac3.mkv -c:v copy -tag:v hvc1 -c:a aac -b:a 192k -movflags +faststart hevc.mp4
ls -la
