// rillbuf: an OpenUI Lang renderer for Emacs.
//
// Test helper: run the sidecar the way Emacs does and talk JSON lines over stdio.
import { spawn } from "node:child_process";
import path from "node:path";
import { fileURLToPath } from "node:url";

const here = path.dirname(fileURLToPath(import.meta.url));
export const SIDECAR = path.join(here, "../bridge/src/index.mjs");

/** A running sidecar: `send(cmd)`, `next(pred)` waits for a matching message, `all` holds them. */
export function startSidecar(args = [], { env } = {}) {
  const child = spawn(process.execPath, [SIDECAR, ...args], {
    stdio: ["pipe", "pipe", "pipe"],
    env: env ?? process.env,
  });
  const all = [];
  const raw = [];
  const waiters = [];
  let buf = "";
  let stderr = "";
  child.stderr.on("data", (d) => (stderr += d));
  child.stdout.on("data", (d) => {
    buf += d;
    let nl;
    while ((nl = buf.indexOf("\n")) >= 0) {
      const line = buf.slice(0, nl);
      buf = buf.slice(nl + 1);
      raw.push(line);
      const msg = JSON.parse(line); // every stdout line must be protocol JSON
      all.push(msg);
      for (const w of [...waiters]) {
        if (w.pred(msg)) {
          waiters.splice(waiters.indexOf(w), 1);
          w.resolve(msg);
        }
      }
    }
  });
  return {
    all,
    raw,
    stderr: () => stderr,
    send: (cmd) => child.stdin.write(JSON.stringify(cmd) + "\n"),
    next(pred, timeoutMs = 5000) {
      const seen = all.find(pred);
      if (seen) return Promise.resolve(seen);
      return new Promise((resolve, reject) => {
        const t = setTimeout(() => reject(new Error(`timeout; got ${JSON.stringify(all.map((m) => m.type))}`)), timeoutMs);
        waiters.push({ pred, resolve: (m) => (clearTimeout(t), resolve(m)) });
      });
    },
    close() {
      child.stdin.end();
      return new Promise((r) => child.on("exit", r));
    },
  };
}
