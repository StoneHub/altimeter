#!/bin/zsh
# Records the stills and the loops in docs/ again: Scripts/demo/record.sh [details|wide|stats|together|add|skydive]
set -euo pipefail
cd "$(dirname "$0")/../.."
mkdir -p build/demo-bin docs
# `altimeter call` would open the installed app, so it gets stand-ins here.
for c in pgrep open; do printf '#!/bin/sh\nexit 0\n' > build/demo-bin/$c; chmod +x build/demo-bin/$c; done
swiftc -O Sources/Altimeter/{Model,Store,Updater,Views,Window}.swift Scripts/demo/main.swift -o build/record
export ALTIMETER_DIR="$PWD/build/demo" PATH="$PWD/build/demo-bin:$PATH"

(( $# )) || set -- details wide stats together add skydive
for scene in "$@"; do
  rm -rf "$ALTIMETER_DIR"
  python3 Samples/sample.py "$ALTIMETER_DIR"
  # Keep the demo isolated in wait-queue mode so submitting notes never touches a live T3 Code session.
  cat > "$ALTIMETER_DIR/settings.json" <<'JSON'
{
  "version": 3,
  "connection": {
    "mode": "claude-wait",
    "noteSend": "queue-only",
    "noThread": "save-only"
  },
  "catchUp": {
    "harness": "antigravity",
    "fallbackOrder": ["antigravity", "codex"],
    "timeoutSeconds": 600
  },
  "harnesses": {}
}
JSON
  if [[ $scene != (together|add|skydive) ]]; then
    build/record "$ALTIMETER_DIR" "$PWD" docs/$scene.png $scene
    continue
  fi
  # Keep four fanned cards in the spatial deck; the flour invoice arrives live in `together`.
  python3 -c "import json,os; print(json.dumps(next(i for i in json.load(open(os.environ['ALTIMETER_DIR'] + '/items.json')) if i['id'] == 'invoice')))" > build/demo-invoice.json
  for id in invoice permit; do ./altimeter remove $id; done
  if [[ $scene == together ]]; then
    # Keep the expanded card focused so both Your Notes and the inline note bar stay visible without scrolling.
    echo '{"id": "launch", "you": null, "updated": null, "thread": null, "chart": null, "draft": null, "steps": null}' | ./altimeter put
  fi
  build/record "$ALTIMETER_DIR" "$PWD" build/$scene.take.mp4 $scene
  # The end dissolves into the start, so it loops without a cut.
  len=$(ffprobe -v error -show_entries format=duration -of csv=p=0 build/$scene.take.mp4)
  ffmpeg -y -loglevel error -i build/$scene.take.mp4 -filter_complex "[0]split[a][b];[a]trim=0.5,setpts=PTS-STARTPTS,fps=30[x];[b]trim=0:0.5,setpts=PTS-STARTPTS,fps=30[y];[x][y]xfade=duration=0.4:offset=$((len - 0.95))" -c:v libx264 -preset ultrafast -crf 8 build/$scene.mp4
  # Same sizes as the loops on monroes.tech: 1600x1000, 30 fps, no audio.
  poster_t=6.0
  [[ $scene == together ]] && poster_t=5.6
  [[ $scene == skydive ]] && poster_t=6.8
  [[ $scene == add ]] && poster_t=5.2
  ffmpeg -y -loglevel error -i build/$scene.mp4 -an -c:v libx264 -preset veryslow -crf 20 -profile:v high -pix_fmt yuv420p -movflags +faststart docs/$scene.mp4 &
  ffmpeg -y -loglevel error -i build/$scene.mp4 -an -c:v libvpx-vp9 -b:v 0 -crf 30 -row-mt 1 -pix_fmt yuv420p docs/$scene.webm &
  ffmpeg -y -loglevel error -ss $poster_t -i build/$scene.mp4 -frames:v 1 -q:v 3 docs/$scene.jpg &
  ffmpeg -y -loglevel error -i build/$scene.mp4 -vf "fps=15,scale=800:-1:flags=lanczos,split[a][b];[a]palettegen=max_colors=200[p];[b][p]paletteuse=dither=bayer:bayer_scale=4:diff_mode=rectangle" docs/$scene.gif &
  wait
done
ls -l docs | awk 'NR > 1 {printf "%7.0f KB  %s\n", $5/1024, $9}'
