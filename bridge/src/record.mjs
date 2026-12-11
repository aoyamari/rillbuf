#!/usr/bin/env node
// rillbuf: an OpenUI Lang renderer for Emacs.
//
// Ask the model once and record the answer as a replayable stream (.jsonl), for offline
// demos (examples/streams). Prints what the runtime made of it.
//   node bridge/src/record.mjs "PROMPT" OUT.jsonl [--system-prompt FILE]   (scripts/record-answer)
import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";
import { createAssistant } from "./assistant.mjs";
import { loadLibrary } from "./library.mjs";
import { Session } from "./session.mjs";

const here = path.dirname(fileURLToPath(import.meta.url));
const args = process.argv.slice(2);
let systemPromptFile = path.join(here, "../../examples/system-prompt.txt");
const rest = [];
for (let i = 0; i < args.length; i++) {
  if (args[i] === "--system-prompt") systemPromptFile = args[++i];
  else rest.push(args[i]);
}
const [prompt, out] = rest;
if (!prompt || !out) {
  process.stderr.write('usage: record.mjs "PROMPT" OUT.jsonl [--system-prompt FILE]\n');
  process.exit(2);
}

console.log = console.info = console.debug = console.warn = (...a) => console.error(...a);
const lib = loadLibrary(path.join(here, "../library/rillbuf.json"));
const frames = [];
let end = null;
let error = null;
const session = new Session({
  lib,
  coalesceMs: 40,
  log: (line) => process.stderr.write(`[record] ${line}\n`),
  send: (m) => {
    if (m.type === "frame") frames.push(m);
    if (m.type === "stream" && m.status === "error") error = m.message;
    if (m.type === "stream" && m.status === "end") end = m;
  },
  ask: createAssistant({
    systemPrompt: () => fs.readFileSync(systemPromptFile, "utf8"),
    log: (line) => process.stderr.write(`[record] ${line}\n`),
  }),
});
const t0 = Date.now();
session.handle({ type: "ask", prompt, record: out });
while (!end) await new Promise((r) => setTimeout(r, 50));
const last = frames.at(-1);
const types = new Set();
const walk = (w) => {
  if (Array.isArray(w)) return w.forEach(walk);
  if (!w || typeof w !== "object") return;
  if (w.$component) types.add(w.$component);
  Object.values(w.props ?? w).forEach(walk);
};
walk(last?.root);
console.error(`model: ${end.model ?? "?"}, ${end.program.length} chars in ${((Date.now() - t0) / 1000).toFixed(1)} s, ${frames.length} frames`);
console.error(`components: ${[...types].sort().join(", ")}`);
console.error(`problems: ${(last?.errors ?? []).map((e) => `${e.code}${e.statementId ? ` in ${e.statementId}` : ""}`).join(", ") || "none"}`);
if (error) console.error(`error: ${error}`);
session.close();
process.exit(end.failed ? 1 : 0);
