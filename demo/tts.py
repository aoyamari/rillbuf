"""Narration for the demo video: one WAV per scene, from demo/narration.json.

Run with the Python that has kokoro-onnx (scripts/record-demo.sh sets it up
outside the repo):

    python demo/tts.py OUT_DIR MODELS_DIR

Writes OUT_DIR/narration/SCENE.wav (24 kHz mono: the cues of a scene with a
short gap between them) and OUT_DIR/narration/timings.json with each cue's
start and length, so the recording can act on the cues and the subtitles can
follow them.  The voice runs locally: the text never leaves the machine.
"""

import json
import os
import sys

import numpy as np
import soundfile as sf
from kokoro_onnx import Kokoro

here = os.path.dirname(os.path.abspath(__file__))
out_dir, models = sys.argv[1], sys.argv[2]
spec = json.load(open(os.path.join(here, "narration.json")))
kokoro = Kokoro(os.path.join(models, "kokoro-v1.0.fp16.onnx"),
                os.path.join(models, "voices-v1.0.bin"))

os.makedirs(os.path.join(out_dir, "narration"), exist_ok=True)
timings = {"scenes": []}
for scene in spec["scenes"]:
    parts, cues, t, rate = [], [], 0.0, 24000
    for i, cue in enumerate(scene["cues"]):
        samples, rate = kokoro.create(cue["say"], voice=spec["voice"],
                                      speed=spec["speed"], lang="en-us")
        # Trim the model's leading and trailing silence, keep 60 ms of air.
        loud = np.nonzero(np.abs(samples) > 0.01)[0]
        if len(loud):
            pad = int(0.06 * rate)
            samples = samples[max(0, loud[0] - pad):loud[-1] + pad]
        if i:
            gap = np.zeros(int(spec["gap"] * rate), dtype=samples.dtype)
            parts.append(gap)
            t += len(gap) / rate
        cues.append({"show": cue["show"], "start": round(t, 3),
                     "length": round(len(samples) / rate, 3)})
        parts.append(samples)
        t += len(samples) / rate
    audio = np.concatenate(parts)
    sf.write(os.path.join(out_dir, "narration", scene["id"] + ".wav"), audio, rate)
    timings["scenes"].append({"id": scene["id"], "length": round(len(audio) / rate, 3),
                              "cues": cues})
    print(f"{scene['id']:12s} {len(audio) / rate:5.2f} s")
total = sum(s["length"] for s in timings["scenes"])
print(f"{'speech':12s} {total:5.2f} s")
json.dump(timings, open(os.path.join(out_dir, "narration", "timings.json"), "w"), indent=1)
