#!/bin/sh
# Gets the samples: a 12 second clip of each video in sources.tsv cut into one frame a second, the web
# screenshots, and background frames of Blender's open films (CC BY) for `synth`.
# Everything goes to $SUBMIST_SAMPLES (default /tmp/submist-ocr-samples). Keep it out of the repository:
# the pictures are other people's work. Needs yt-dlp, ffmpeg, node 22+ and Google Chrome.
# A video that asks for a sign-in or a captcha is skipped, not worked around.
set -u
cd "$(dirname "$0")" || exit
out=${SUBMIST_SAMPLES:-/tmp/submist-ocr-samples}
mkdir -p "$out/video" "$out/frames" "$out/backgrounds"
tab=$(printf '\t')
grep -v '^#' sources.tsv | while IFS=$tab read -r name url start kind _; do
  [ -d "$out/frames/$name" ] && continue
  if [ "$kind" = web ]; then
    node web.mjs "$out/frames/$name" "$url" "$start" </dev/null || echo "skipped $name"
    continue
  fi
  # YouTube sometimes refuses the first request for a section, so try three times.
  for attempt in 1 2 3; do
    yt-dlp --no-warnings --no-playlist -q -f "bv*[height<=1080][vcodec^=avc1]/bv*[height<=1080]/b[height<=1080]" \
      --download-sections "*$start-$((start + 12))" --remux-video mp4 -o "$out/video/$name.%(ext)s" "$url" </dev/null && break
    sleep $((attempt * 5))
  done
  [ -e "$out/video/$name.mp4" ] || { echo "skipped $name"; continue; }
  mkdir -p "$out/frames/$name"
  ffmpeg -nostdin -loglevel error -y -i "$out/video/$name.mp4" -vf fps=1 -frames:v 12 "$out/frames/$name/%02d.png"
  sleep 2
done
for n in 00800 02000 03000 04200 05400 06600 07800 09000 10500 12000 13500 15500; do
  [ -s "$out/backgrounds/tos_$n.png" ] || curl -sfL -o "$out/backgrounds/tos_$n.png" \
    "https://media.xiph.org/tearsofsteel/tearsofsteel-1080-png/graded_edit_final_$n.png"
done
for n in 1500 2600 3400 4600 5600 6800 7600 9000 10200 11400 12600 13800; do
  [ -s "$out/backgrounds/sintel_$n.png" ] || curl -sfL -o "$out/backgrounds/sintel_$n.png" \
    "https://media.xiph.org/sintel/sintel-2k-png/$(printf %08d $n).png"
done
