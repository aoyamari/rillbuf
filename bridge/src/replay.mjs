// rillbuf: an OpenUI Lang renderer for Emacs.
//
// Replay a recorded answer as a stream, so the UI can be shown growing without a model.
//
// Formats:
//   *.jsonl  a recorded stream: one JSON object per line, {"delay": ms, "text": "chunk"}.
//            Lines without "text" (such as a header {"rillbuf": "stream", "prompt": ...}) are
//            skipped. `delay` is the wait before the chunk, as recorded.
//   other    plain OpenUI Lang (or markdown with a fenced program): cut into chunks of
//            `chunkChars` characters, `delayMs` apart.
import fs from "node:fs/promises";

/** Resolve after `ms`, or reject with an AbortError when `signal` aborts. */
function sleep(ms, signal) {
  return new Promise((resolve, reject) => {
    if (signal?.aborted) return reject(signal.reason);
    const t = setTimeout(resolve, ms);
    signal?.addEventListener(
      "abort",
      () => {
        clearTimeout(t);
        reject(signal.reason);
      },
      { once: true },
    );
  });
}

/** The chunks of a file as `[{delay, text}]`. */
export async function readStream(path, { chunkChars = 24, delayMs = 30 } = {}) {
  const raw = await fs.readFile(path, "utf8");
  if (path.endsWith(".jsonl")) {
    return raw
      .split("\n")
      .filter((line) => line.trim())
      .map((line) => JSON.parse(line))
      .filter((o) => typeof o.text === "string")
      .map((o) => ({ delay: Number(o.delay) || 0, text: o.text }));
  }
  const chunks = [];
  for (let i = 0; i < raw.length; i += chunkChars) {
    chunks.push({ delay: delayMs, text: raw.slice(i, i + chunkChars) });
  }
  return chunks;
}

/**
 * Feed the chunks of `path` to `onChunk` with their timing, divided by `speed`.
 * Rejects with the abort reason when `signal` aborts.
 */
export async function replay(path, { speed = 1, signal, onChunk, ...options }) {
  const chunks = await readStream(path, options);
  const factor = speed > 0 ? 1 / speed : 1;
  for (const { delay, text } of chunks) {
    if (delay > 0) await sleep(delay * factor, signal);
    if (signal?.aborted) throw signal.reason;
    onChunk(text);
  }
}
