"""Turn the recording into the demo video, then check the video.

    python3 demo/build.py OUT_DIR

Reads OUT_DIR/demo.cast and marks.json (demo/drive.py) and the narration
(demo/tts.py).  The wait while `make conformance` runs its Emacs tests prints
nothing; that silence is shortened (marked in the subtitles).  Nothing else in
the recording is cut or sped up.  agg draws the terminal at its final size, so
the text is never scaled; ffmpeg puts it on a 1920x1080 frame, burns the
subtitles in under it and lays the narration over it.

Writes OUT_DIR/demo.mp4, OUT_DIR/frames/*.png (key frames to look at) and
prints the checks: length 50-60 s, 1920x1080, H.264 video and an audio stream.
"""

import json
import os
import subprocess
import sys

out = os.path.abspath(sys.argv[1])
AGG = os.environ.get("AGG", os.path.expanduser("~/.local/bin/agg"))
FONT_SIZE, LINE_HEIGHT, TOP = 24, 1.2, 20
W, H, FPS = 1920, 1080, 30
# Dark theme close to Emacs's modus-vivendi: background, foreground, 16 colors.
THEME = ("000000,ffffff,000000,ff5f59,44bc44,d0bc00,2fafff,feacd0,00d3d0,c6daff,"
         "535353,ff6b55,00c06f,fec43f,79a8ff,b6a0ff,6ae4b9,ffffff")
MAX_SILENCE = 0.7  # longest pause kept while make conformance runs its tests

marks = json.load(open(os.path.join(out, "marks.json")))
narration = json.load(open(os.path.join(out, "narration", "timings.json")))["scenes"]
lines = open(os.path.join(out, "demo.cast")).read().splitlines()
header, events = json.loads(lines[0]), [json.loads(l) for l in lines[1:] if l.strip()]

# The driver's clock against the recording's: the first key typed is echoed
# back as a one-character event.
first_echo = next(e[0] for e in events if e[1] == "o" and e[2] == "e")
offset = first_echo - marks["events"]["first_key"]

# Shorten the silent test run after the Bridge line; stop at the end mark.
squeeze_from = marks["events"]["bridge"] + offset
stop = marks["events"]["end"] + offset
kept, shift, last = [], 0.0, None
cuts = []  # (cast time where the cut starts, seconds removed)
for t, kind, data in events:
    if t > stop:
        break
    if last is not None and t > squeeze_from and t - last > MAX_SILENCE:
        cuts.append((last, t - last - MAX_SILENCE))
        shift += t - last - MAX_SILENCE
    kept.append([round(t - shift, 6), kind, data])
    last = t
end_t = stop - shift


def video_time(driver_t):
    """A time on the driver's clock as a time in the video.  A cut keeps the
    first MAX_SILENCE seconds of a pause and drops the rest; a time inside the
    dropped part lands where the cut is."""
    t = driver_t + offset
    return t - sum(min(max(t - start - MAX_SILENCE, 0.0), d) for start, d in cuts)


cut_cast = os.path.join(out, "demo-cut.cast")
with open(cut_cast, "w") as f:
    f.write(json.dumps(header) + "\n")
    for e in kept:
        f.write(json.dumps(e) + "\n")

gif = os.path.join(out, "terminal.gif")
subprocess.run([AGG, "--font-size", str(FONT_SIZE), "--line-height", str(LINE_HEIGHT),
                "--theme", THEME, "--fps-cap", str(FPS), "--idle-time-limit", "1000",
                "--last-frame-duration", "0.1", "--no-loop", cut_cast, gif],
               check=True, stderr=subprocess.DEVNULL)

# Narration: each scene starts its audio 0.15 s after the scene, never before
# the previous scene's audio has ended.
audio, ends = [], 0.0
for scene in narration:
    start = max(video_time(marks["scenes"][scene["id"]]) + 0.15, ends + 0.2)
    audio.append((scene, start))
    ends = start + scene["length"]
total = round(max(end_t, ends + 1.0), 2)


def ass_time(t):
    t = max(0.0, t)
    return f"{int(t // 3600)}:{int(t % 3600 // 60):02d}:{t % 60:05.2f}"


cues = []
for scene, start in audio:
    for cue in scene["cues"]:
        cues.append([start + cue["start"], start + cue["start"] + cue["length"] + 0.3, cue["show"]])
for i in range(len(cues) - 1):
    cues[i][1] = min(cues[i][1], cues[i + 1][0] - 0.05)
if cuts:
    # Say so where the recording was shortened (the longest cut).
    start, d = max(cuts, key=lambda c: c[1])
    at = start + MAX_SILENCE - sum(dd for s, dd in cuts if s < start) - 0.2
    # Just under the terminal, at the right: clear of the subtitles.
    cues.append([at, at + 1.8, f"{{\\an9\\pos({W - 110},{TOP + 912})\\fs26\\c&H9E9E9E&}}(test run shortened)"])
ass = os.path.join(out, "subtitles.ass")
with open(ass, "w") as f:
    f.write(f"""[Script Info]
ScriptType: v4.00+
PlayResX: {W}
PlayResY: {H}
WrapStyle: 0

[V4+ Styles]
Format: Name, Fontname, Fontsize, PrimaryColour, SecondaryColour, OutlineColour, BackColour, Bold, Italic, Underline, StrikeOut, ScaleX, ScaleY, Spacing, Angle, BorderStyle, Outline, Shadow, Alignment, MarginL, MarginR, MarginV, Encoding
Style: Default,Noto Sans,40,&H00FFFFFF,&H000000FF,&H00000000,&H80000000,0,0,0,0,100,100,0,0,1,1.2,0,2,120,120,48,1

[Events]
Format: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text
""")
    for start, stop_, text in cues:
        f.write(f"Dialogue: 0,{ass_time(start)},{ass_time(stop_)},Default,,0,0,0,,{text}\n")

mp4 = os.path.join(out, "demo.mp4")
inputs, chains, labels = ["-i", gif], [], []
for i, (scene, start) in enumerate(audio, 1):
    inputs += ["-i", os.path.join(out, "narration", scene["id"] + ".wav")]
    ms = int(start * 1000)
    chains.append(f"[{i}:a]aresample=48000,adelay={ms}|{ms}[a{i}]")
    labels.append(f"[a{i}]")
graph = ";".join([
    f"[0:v]fps={FPS},pad={W}:{H}:(ow-iw)/2:{TOP}:color=black,"
    f"tpad=stop_mode=clone:stop_duration={total},trim=duration={total},"
    f"subtitles={ass},fade=t=in:st=0:d=0.4,fade=t=out:st={total - 0.6}:d=0.6[v]",
    *chains,
    f"{''.join(labels)}amix=inputs={len(labels)}:normalize=0,"
    f"loudnorm=I=-16:TP=-1.5:LRA=7,aresample=48000,"
    f"apad=whole_dur={total},atrim=duration={total},afade=t=out:st={total - 0.6}:d=0.6[a]",
])
subprocess.run(["ffmpeg", "-y", "-v", "error", *inputs, "-filter_complex", graph,
                "-map", "[v]", "-map", "[a]", "-c:v", "libx264", "-preset", "slow", "-crf", "18",
                "-pix_fmt", "yuv420p", "-r", str(FPS), "-c:a", "aac", "-b:a", "160k",
                "-ar", "48000", "-movflags", "+faststart", "-t", str(total), mp4], check=True)

# ─── Checks ───
probe = json.loads(subprocess.run(
    ["ffprobe", "-v", "error", "-show_format", "-show_streams", "-of", "json", mp4],
    check=True, capture_output=True, text=True).stdout)
video = next(s for s in probe["streams"] if s["codec_type"] == "video")
audios = [s for s in probe["streams"] if s["codec_type"] == "audio"]
duration = float(probe["format"]["duration"])
checks = {
    "duration 50-60 s": 50 <= duration <= 60,
    "1920x1080": (video["width"], video["height"]) == (W, H),
    "H.264 video": video["codec_name"] == "h264",
    "audio stream": bool(audios),
}
print(f"{mp4}: {duration:.2f} s, {video['width']}x{video['height']} {video['codec_name']}, "
      f"audio: {', '.join(a['codec_name'] + ' ' + a['sample_rate'] + ' Hz' for a in audios) or 'none'}, "
      f"{int(probe['format']['size']) / 1e6:.1f} MB")

# Key frames, to look at.
frames = {
    "0-thinking": marks["scenes"]["stream"] - 1.0,
    "1-streamed": marks["events"]["done"] + 0.4,
    "2-folded": marks["events"]["folded"] + 0.7,
    "3-tabs-code": marks["events"]["tabs"] + 1.0,
    "4-completing-read": marks["events"]["completions"] + 0.7,
    "5-state": marks["events"]["state"] + 0.3,
    "6-source": marks["events"]["source"] + 0.8,
    "7-pipe": marks["events"]["pipe"] + 1.0,
}
os.makedirs(os.path.join(out, "frames"), exist_ok=True)
shots = [(name, video_time(t)) for name, t in frames.items()] + [("8-conformance", total - 0.8)]
for name, t in shots:
    subprocess.run(["ffmpeg", "-y", "-v", "error", "-ss", f"{t:.2f}", "-i", mp4, "-frames:v", "1",
                    os.path.join(out, "frames", name + ".png")], check=True)
    print(f"frame {name:18s} at {t:5.2f} s")
print(f"shortened: {sum(d for _, d in cuts):.1f} s of silence while the tests ran")
for name, ok in checks.items():
    print(f"{'ok  ' if ok else 'FAIL'} {name}")
sys.exit(0 if all(checks.values()) else 1)
