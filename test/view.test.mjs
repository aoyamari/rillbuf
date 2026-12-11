// rillbuf: an OpenUI Lang renderer for Emacs.
//
// Smoke test of scripts/rillbuf-view: the real script and a real `emacs -nw`, in a
// pseudo-terminal made by util-linux `script`. test/view-smoke.el saves the answer buffer
// once the answer is finished and exits.
//   node --test test/view.test.mjs
import assert from "node:assert/strict";
import { spawn, spawnSync } from "node:child_process";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { test } from "node:test";
import { fileURLToPath } from "node:url";

const here = path.dirname(fileURLToPath(import.meta.url));
const root = path.join(here, "..");
const hasScript = spawnSync("script", ["--version"]).status === 0;
const skip = hasScript ? false : "util-linux script is not installed";

/** Run shell `command` in a pseudo-terminal with the smoke Emacs; resolve with what it saw. */
function runInTty(command, { timeoutMs = 30000 } = {}) {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), "rillbuf-view-test-"));
  const out = path.join(dir, "answer.txt");
  const tmp = path.join(dir, "tmp");
  fs.mkdirSync(tmp);
  const env = {
    ...process.env,
    TERM: "xterm-256color",
    EMACS: path.join(here, "view-smoke-emacs"),
    RILLBUF_SMOKE_OUT: out,
    TMPDIR: tmp,
  };
  return new Promise((resolve, reject) => {
    // -e: exit with the command's status; -q: no banner; the typescript goes nowhere.
    const child = spawn("script", ["-qec", command, "/dev/null"], { cwd: root, env, stdio: ["pipe", "pipe", "pipe"] });
    let tty = "";
    child.stdout.on("data", (d) => (tty += d));
    child.stderr.on("data", (d) => (tty += d));
    const timer = setTimeout(() => {
      child.kill("SIGKILL");
      reject(new Error(`timed out: ${command}`));
    }, timeoutMs);
    child.on("exit", (code) => {
      clearTimeout(timer);
      const answer = fs.existsSync(out) ? fs.readFileSync(out, "utf8") : null;
      // Only the script's own folder counts (Emacs may leave native-comp files there).
      const leftovers = fs.readdirSync(tmp).filter((f) => f.startsWith("rillbuf-view."));
      fs.rmSync(dir, { recursive: true });
      resolve({ code, answer, tty, leftovers });
    });
  });
}

test("a pipe streams into the answer until it closes", { skip }, async () => {
  const r = await runInTty(
    `(printf 'root = Stack([a, b])\\na = TextContent("first part")\\n'; sleep 1; printf 'b = TextContent("second part")\\n') | scripts/rillbuf-view --name smoke`,
  );
  assert.equal(r.code, 0, r.tty);
  assert.match(r.answer, /^buffer: \*rillbuf: smoke\*\nstate: done\n---\nfirst part\nsecond part\n$/);
  assert.deepEqual(r.leftovers, [], "the named pipe's folder is removed");
});

test("a recorded stream replays", { skip }, async () => {
  const r = await runInTty("scripts/rillbuf-view examples/streams/tickets.jsonl --speed 50");
  assert.equal(r.code, 0, r.tty);
  assert.match(r.answer, /state: done/);
  assert.match(r.answer, /Support ticket/);
});

test("--render shows a program, whatever its file name", { skip }, async () => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), "rillbuf-odd-"));
  const odd = path.join(dir, `it's "odd" $(touch pwned).oui`);
  fs.writeFileSync(odd, 'root = TextContent("odd name, fine")\n');
  try {
    const r = await runInTty(`scripts/rillbuf-view --render '${odd.replace(/'/g, "'\\''")}'`);
    assert.equal(r.code, 0, r.tty);
    assert.match(r.answer, /odd name, fine/);
    assert.ok(!fs.existsSync(path.join(root, "pwned")) && !fs.existsSync("pwned"), "the file name is not run");
  } finally {
    fs.rmSync(dir, { recursive: true });
  }
});

test("mistakes give usage errors", { skip }, async () => {
  const none = await runInTty("scripts/rillbuf-view");
  assert.equal(none.code, 2);
  assert.match(none.tty, /give a file, or pipe OpenUI Lang in/);
  const missing = await runInTty("scripts/rillbuf-view /nonexistent.oui");
  assert.equal(missing.code, 1);
  assert.match(missing.tty, /cannot read \/nonexistent\.oui/);
  const bad = await runInTty("scripts/rillbuf-view --frobnicate");
  assert.equal(bad.code, 2);
  assert.match(bad.tty, /unknown option --frobnicate/);
});

test("--help needs no terminal", () => {
  const r = spawnSync(path.join(root, "scripts/rillbuf-view"), ["--help"], { encoding: "utf8" });
  assert.equal(r.status, 0);
  assert.match(r.stdout, /some-command \| rillbuf-view/);
});
