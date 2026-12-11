// rillbuf: an OpenUI Lang renderer for Emacs.
//
// Replay a recorded answer as a stream, so the UI can be shown growing without a model.
//
// Formats:
//   *.jsonl  a recorded stream: one JSON object per line, {"delay": ms, "text": "chunk"}, or
//            {"delay": ms, "thinking": chars} while a reasoning model thinks (the count only,
//            never the reasoning). The first other line is a header {"rillbuf": "stream",
//            "prompt": ...}. `delay` is the wait before the line, as recorded.
//   other    plain OpenUI Lang (lang-core also finds a program fenced in prose): cut into chunks of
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

/**
 * The chunks of a file as `[{delay, text}]`. For a recorded stream, the array's `header`
 * property holds its first line without text (prompt, model, date), if any.
 */
export async function readStream(path, { chunkChars = 24, delayMs = 30 } = {}) {
  const raw = await fs.readFile(path, "utf8");
  if (path.endsWith(".jsonl")) {
    const objects = raw
      .split("\n")
      .filter((line) => line.trim())
      .map((line) => JSON.parse(line));
    const isChunk = (o) => typeof o.text === "string" || typeof o.thinking === "number";
    const chunks = objects
      .filter(isChunk)
      .map((o) =>
        typeof o.text === "string"
          ? { delay: Number(o.delay) || 0, text: o.text }
          : { delay: Number(o.delay) || 0, thinking: o.thinking },
      );
    chunks.header = objects.find((o) => !isChunk(o)) ?? null;
    return chunks;
  }
  const chunks = [];
  for (let i = 0; i < raw.length; i += chunkChars) {
    chunks.push({ delay: delayMs, text: raw.slice(i, i + chunkChars) });
  }
  return chunks;
}

/**
 * Feed the chunks of `path` to `onChunk` (text) and `onThinking` (a count of reasoning
 * characters) with their timing, divided by `speed`. Rejects with the abort reason when
 * `signal` aborts.
 */
export async function replay(path, { speed = 1, signal, onChunk, onThinking, onHeader, ...options }) {
  const chunks = await readStream(path, options);
  if (chunks.header) onHeader?.(chunks.header);
  const factor = speed > 0 ? 1 / speed : 1;
  for (const chunk of chunks) {
    if (chunk.delay > 0) await sleep(chunk.delay * factor, signal);
    if (signal?.aborted) throw signal.reason;
    if (chunk.text !== undefined) onChunk(chunk.text);
    else onThinking?.(chunk.thinking);
  }
}
