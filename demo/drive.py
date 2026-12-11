"""Record the demo: a real bash and emacs -nw session, typed by this script.

    python3 demo/drive.py OUT_DIR

asciinema records a shell in a tmux pane of its own (a private tmux socket,
120x30); this script types into it with tmux send-keys and watches the pane
with capture-pane.  Each scene's keys run on the cues of the narration
(OUT_DIR/narration/timings.json, from demo/tts.py), and a scene lasts at least
as long as its narration.  Writes OUT_DIR/demo.cast and OUT_DIR/marks.json:
when each scene and cue started, on this script's clock, plus the time of the
first key typed so build.py can line the clock up with the recording's.
"""

import json
import os
import re
import shlex
import subprocess
import sys
import time

COLS, ROWS = 120, 30
SOCKET = "rillbuf-demo"
REPO = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
out_dir = os.path.abspath(sys.argv[1])
timings = {s["id"]: s for s in json.load(open(os.path.join(out_dir, "narration", "timings.json")))["scenes"]}
cast = os.path.join(out_dir, "demo.cast")

t0 = None
marks = {"scenes": {}, "cues": {}, "events": {}}


def now():
    return time.monotonic() - t0


def tmux(*args, capture=False):
    r = subprocess.run(["tmux", "-L", SOCKET, *args], check=True, text=True,
                       capture_output=capture)
    return r.stdout


def keys(*names):
    """Press keys by tmux name: "C-x", "M-x", "Enter", "Tab"..."""
    tmux("send-keys", "-t", "demo", *names)
    time.sleep(0.05)


def type_text(text, cps=32):
    """Type TEXT a character at a time, as a quick typist would."""
    for ch in text:
        if "first_key" not in marks["events"]:
            marks["events"]["first_key"] = now()
        tmux("send-keys", "-t", "demo", "-l", ch)
        time.sleep(1 / cps)


def screen():
    return tmux("capture-pane", "-p", "-t", "demo", capture=True)


def wait_for(text, timeout=20):
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        if text in screen():
            return
        time.sleep(0.05)
    raise SystemExit(f"demo: timed out waiting for {text!r} on screen:\n{screen()}")


def wait_re(pattern, timeout=20):
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        if re.search(pattern, screen()):
            return
        time.sleep(0.05)
    raise SystemExit(f"demo: timed out waiting for /{pattern}/ on screen:\n{screen()}")


def until(t):
    """Sleep until T seconds on the clock."""
    delay = t - now()
    if delay > 0:
        time.sleep(delay)


class Scene:
    """A scene of the narration: cue(i) waits for the start of its cue i."""

    def __init__(self, sid, start=None):
        self.id, self.t = sid, now() if start is None else start
        self.narration = timings[sid]
        marks["scenes"][sid] = self.t

    def cue(self, i):
        t = self.t + 0.15 + self.narration["cues"][i]["start"]
        until(t)
        marks["cues"][f"{self.id}/{i}"] = t

    def end(self, hold=0.4):
        until(self.t + 0.15 + self.narration["length"] + hold)


def main():
    global t0
    if os.path.exists(cast):
        os.remove(cast)
    subprocess.run(["tmux", "-L", SOCKET, "kill-server"], capture_output=True)
    shell = f"bash --noprofile --rcfile {shlex.quote(os.path.join(REPO, 'demo/bashrc'))} -i"
    t0 = time.monotonic()
    tmux("new-session", "-d", "-s", "demo", "-x", str(COLS), "-y", str(ROWS), "-c", REPO,
         "env", "TERM=xterm-256color", "COLORTERM=truecolor",
         "asciinema", "rec", "-q", "--overwrite", "-c", shell, cast)
    tmux("set-option", "-t", "demo", "status", "off")
    wait_for("rillbuf $")
    time.sleep(0.6)

    # 1. Open Emacs and replay a recorded answer; the model thinks first.
    s = Scene("intro")
    type_text("emacs -nw -Q -L lisp -l rillbuf -l demo/init.el", cps=40)
    keys("Enter")
    wait_for("*scratch*")
    time.sleep(0.7)
    keys("M-x")
    type_text("rillbuf-replay-file", cps=26)
    keys("Enter")
    wait_for("Replay OpenUI answer")
    time.sleep(0.3)
    type_text("streams/vps-setup.jsonl", cps=30)
    keys("Enter")
    wait_for("thinking")

    # 2. The answer streams in; scroll while it does.
    wait_for("streaming", timeout=30)
    s.end(hold=0)  # the intro narration has the floor until it ends
    s = Scene("stream", start=max(now(), marks["scenes"]["intro"] + 0.15 + timings["intro"]["length"]))
    marks["events"]["streaming"] = now()
    # Scroll as soon as the answer is taller than the window (the mode line
    # says Top instead of All), while the rest is still arriving.
    wait_re(r"jsonl\*\s+Top\s", timeout=30)
    keys("C-v")
    marks["events"]["scrolled"] = now()
    wait_for("jsonl done", timeout=30)
    marks["events"]["done"] = now()
    s.end(hold=0.6)

    # 3. Fold a card with TAB, switch tabs, highlighted code.
    s = Scene("emacs")
    keys("M-<")
    time.sleep(0.4)
    keys("C-c", "C-n")
    time.sleep(0.5)
    keys("Tab")
    marks["events"]["folded"] = now()
    time.sleep(1.6)
    keys("Tab")
    s.cue(1)
    type_text("]")
    time.sleep(0.2)
    keys("C-l")
    keys("C-l")
    marks["events"]["tabs"] = now()
    s.end(hold=0.5)

    # 4. A select through completing-read; the value is in the runtime's state.
    s = Scene("form")
    keys("M->")
    time.sleep(0.3)
    for _ in range(4):
        keys("p")
        time.sleep(0.3)
    keys("Enter")
    wait_for("(default")
    time.sleep(0.4)
    keys("Tab")
    marks["events"]["completions"] = now()
    s.cue(1)
    type_text("EU", cps=8)
    keys("Tab")
    time.sleep(0.5)
    keys("Enter")
    wait_for("[EU West")
    time.sleep(0.5)
    keys("v")
    wait_for("$region")
    marks["events"]["state"] = now()
    s.end(hold=0.5)
    keys("C-x", "1")

    # 5. The raw source, and back with C-x b.
    s = Scene("source")
    keys("s")
    marks["events"]["source"] = now()
    s.cue(1)
    keys("C-x", "b")
    time.sleep(0.3)
    keys("Enter")
    s.end(hold=0.5)

    # 6. A pipe into scripts/rillbuf-view.
    keys("C-x", "C-c")
    wait_for("rillbuf $")
    s = Scene("pipe")
    type_text("cat examples/tickets-basic.oui | scripts/rillbuf-view", cps=45)
    keys("Enter")
    wait_for("Support tickets")
    marks["events"]["pipe"] = now()
    s.end(hold=1.0)
    keys("C-x", "C-c")
    wait_for("rillbuf $")

    # 7. make conformance.
    s = Scene("conformance")
    type_text("make -s conformance", cps=30)
    keys("Enter")
    wait_for("Bridge interactions", timeout=120)
    marks["events"]["bridge"] = now()
    wait_for("Rendered:", timeout=300)
    marks["events"]["rendered"] = now()
    time.sleep(1.5)
    marks["events"]["end"] = now()
    time.sleep(0.8)  # nothing typed after the end mark makes it into the video

    type_text("exit")
    keys("Enter")
    for _ in range(100):
        if subprocess.run(["tmux", "-L", SOCKET, "has-session", "-t", "demo"],
                          capture_output=True).returncode:
            break
        time.sleep(0.1)
    subprocess.run(["tmux", "-L", SOCKET, "kill-server"], capture_output=True)
    json.dump(marks, open(os.path.join(out_dir, "marks.json"), "w"), indent=1)
    print(f"recorded {cast} ({marks['events']['end']:.1f} s on the clock)")


try:
    main()
finally:
    # Never leave the private tmux server (and the Emacs in it) behind.
    subprocess.run(["tmux", "-L", SOCKET, "kill-server"], capture_output=True)
