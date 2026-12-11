#!/bin/sh
# Make the demo video: record a real emacs -nw session, narrate it, check it.
#
#   scripts/record-demo.sh [OUT_DIR]      (default: ~/rillbuf-demo)
#
# Everything it makes or downloads goes to OUT_DIR, outside the repository:
# the narration (Kokoro, a local text-to-speech model: the text never leaves
# the machine), the asciinema recording, the key frames and OUT_DIR/demo.mp4.
# Needs: emacs 29, node (make install done), tmux, asciinema, agg, ffmpeg with
# libass, uv, fonts JetBrains Mono and Noto Sans.  It replays a recorded
# answer, so no API key is used.
set -eu
repo=$(cd "$(dirname "$0")/.." && pwd)
out=${1:-$HOME/rillbuf-demo}
models="$out/models"
release=https://github.com/thewh1teagle/kokoro-onnx/releases/download/model-files-v1.0

for tool in emacs node tmux asciinema ffmpeg ffprobe uv; do
  command -v "$tool" >/dev/null || { echo "record-demo: $tool is missing" >&2; exit 2; }
done
[ -x "${AGG:-$HOME/.local/bin/agg}" ] || command -v agg >/dev/null ||
  { echo "record-demo: agg is missing (https://github.com/asciinema/agg)" >&2; exit 2; }
make -s -C "$repo" installed

mkdir -p "$models"
if [ ! -x "$out/.venv/bin/python" ]; then
  uv venv -q --python 3.12 "$out/.venv"
  uv pip install -q --python "$out/.venv/bin/python" kokoro-onnx==0.6.1 soundfile==0.14.0
fi
fetch() {  # fetch NAME SHA256
  if [ ! -f "$models/$1" ]; then
    curl -fL --retry 2 -o "$models/$1.part" "$release/$1"
    mv "$models/$1.part" "$models/$1"
  fi
  echo "$2  $models/$1" | sha256sum -c --quiet -
}
fetch kokoro-v1.0.fp16.onnx c1610a859f3bdea01107e73e50100685af38fff88f5cd8e5c56df109ec880204
fetch voices-v1.0.bin bca610b8308e8d99f32e6fe4197e7ec01679264efed0cac9140fe9c29f1fbf7d

cd "$repo"
"$out/.venv/bin/python" demo/tts.py "$out" "$models"
python3 demo/drive.py "$out"
python3 demo/build.py "$out"
