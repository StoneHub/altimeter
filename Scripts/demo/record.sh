#!/bin/zsh
# Records the stills and the loop in docs/ again: Scripts/demo/record.sh [details|wide|stats|together|add|skydive]
set -euo pipefail
cd "$(dirname "$0")/../.."
mkdir -p build/demo-bin docs
# `altimeter call` would open the installed app, so it gets stand-ins here.
for c in pgrep open; do printf '#!/bin/sh\nexit 0\n' > build/demo-bin/$c; chmod +x build/demo-bin/$c; done
swiftc -O Sources/Altimeter/{Model,Store,Views,Window}.swift Scripts/demo/main.swift -o build/record
export ALTIMETER_DIR="$PWD/build/demo" PATH="$PWD/build/demo-bin:$PATH"

(( $# )) || set -- details wide stats together add skydive
for scene in "$@"; do
  python3 Samples/sample.py "$ALTIMETER_DIR"
  if [[ $scene != (together|add|skydive) ]]; then build/record "$ALTIMETER_DIR" "$PWD" docs/$scene.png $scene; continue; fi
  # A shorter list reads better in a loop. The invoice arrives while it plays.
  python3 -c "import json,os; print(json.dumps(next(i for i in json.load(open(os.environ['ALTIMETER_DIR'] + '/items.json')) if i['id'] == 'invoice')))" > build/demo-invoice.json
  for id in invoice menu sam permit; do ./altimeter remove $id; done
  echo '{"id": "launch", "metrics": null}' | ./altimeter put
  build/record "$ALTIMETER_DIR" "$PWD" build/$scene.take.mp4 $scene
  # The end dissolves into the start, so it loops without a cut.
  len=$(ffprobe -v error -show_entries format=duration -of csv=p=0 build/$scene.take.mp4)
  ffmpeg -y -loglevel error -i build/$scene.take.mp4 -filter_complex "[0]split[a][b];[a]trim=0.5,setpts=PTS-STARTPTS,fps=30[x];[b]trim=0:0.5,setpts=PTS-STARTPTS,fps=30[y];[x][y]xfade=duration=0.4:offset=$((len - 0.95))" -c:v libx264 -preset ultrafast -crf 8 build/$scene.mp4
  # Same sizes as the loops on monroes.tech: 1600x1000, 30 fps, no audio.
  ffmpeg -y -loglevel error -i build/$scene.mp4 -an -c:v libx264 -preset veryslow -crf 20 -profile:v high -pix_fmt yuv420p -movflags +faststart docs/$scene.mp4 &
  ffmpeg -y -loglevel error -i build/$scene.mp4 -an -c:v libvpx-vp9 -b:v 0 -crf 30 -row-mt 1 -pix_fmt yuv420p docs/$scene.webm &
  ffmpeg -y -loglevel error -ss 6.5 -i build/$scene.mp4 -frames:v 1 -q:v 3 docs/$scene.jpg &
  ffmpeg -y -loglevel error -i build/$scene.mp4 -vf "fps=15,scale=800:-1:flags=lanczos,split[a][b];[a]palettegen=max_colors=200[p];[b][p]paletteuse=dither=bayer:bayer_scale=4:diff_mode=rectangle" docs/$scene.gif &
  wait
done
ls -l docs | awk 'NR > 1 {printf "%7.0f KB  %s\n", $5/1024, $9}'
