#!/usr/bin/env node
// rillbuf: an OpenUI Lang renderer for Emacs.
//
// The sidecar Emacs starts, one per rillbuf buffer. Protocol v1 (docs/protocol.md):
// commands arrive on stdin and messages leave on stdout, one JSON object per line.
// stdout carries protocol lines only; every log line goes to stderr.
//
//   node bridge/src/index.mjs [--library LIB.json] [--coalesce-ms 40] [--functions MOD.mjs]
//                             [--system-prompt FILE]
//
// --system-prompt is the model's system prompt for `ask` (default examples/system-prompt.txt,
// made by `make system-prompt`). The model is DeepSeek's: see deepseek.mjs for its settings.
//
// --functions names an ES module whose default export maps custom function names
// (`@Name(...)` in the library) to implementations taking a named-args object.
import fs from "node:fs";
import path from "node:path";
import readline from "node:readline";
import { fileURLToPath, pathToFileURL } from "node:url";
import { createAssistant } from "./assistant.mjs";
import { loadLibrary } from "./library.mjs";
import { PROTOCOL, Session } from "./session.mjs";

const here = path.dirname(fileURLToPath(import.meta.url));

// Protect the protocol channel: nothing but protocol lines may reach stdout.
const writeOut = process.stdout.write.bind(process.stdout);
console.log = console.info = console.debug = console.warn = (...a) => console.error(...a);
const log = (line) => process.stderr.write(`[rillbuf-bridge] ${line}\n`);
const send = (msg) => writeOut(JSON.stringify(msg) + "\n");

function parseArgs(argv) {
  const opts = {
    library: path.join(here, "../library/rillbuf.json"),
    coalesceMs: 40,
    functions: null,
    systemPrompt: path.join(here, "../../examples/system-prompt.txt"),
  };
  for (let i = 0; i < argv.length; i++) {
    const a = argv[i];
    if (a === "--library") opts.library = argv[++i];
    else if (a === "--coalesce-ms") opts.coalesceMs = Number(argv[++i]);
    else if (a === "--functions") opts.functions = argv[++i];
    else if (a === "--system-prompt") opts.systemPrompt = argv[++i];
    else if (a === "--help" || a === "-h") {
      process.stderr.write(
        "usage: index.mjs [--library LIB.json] [--coalesce-ms N] [--functions MOD.mjs] [--system-prompt FILE]\n",
      );
      process.exit(0);
    } else {
      log(`unknown argument ${a}`);
      process.exit(2);
    }
  }
  return opts;
}

const langCoreVersion = () => {
  try {
    const pkg = path.join(here, "../node_modules/@openuidev/lang-core/package.json");
    return JSON.parse(fs.readFileSync(pkg, "utf8")).version;
  } catch {
    return null;
  }
};

async function main() {
  const opts = parseArgs(process.argv.slice(2));
  const functions = opts.functions
    ? (await import(pathToFileURL(path.resolve(opts.functions)).href)).default
    : {};
  const lib = loadLibrary(opts.library, { functions });
  const systemPrompt = () => {
    try {
      return fs.readFileSync(opts.systemPrompt, "utf8");
    } catch {
      throw new Error(`no system prompt at ${opts.systemPrompt}: run make system-prompt`);
    }
  };
  const ask = createAssistant({ systemPrompt, log });
  const session = new Session({ lib, send, log, coalesceMs: opts.coalesceMs, ask });

  process.on("unhandledRejection", (e) => log(`unhandled rejection: ${e?.stack ?? e}`));
  process.on("SIGTERM", () => {
    session.close();
    process.exit(0);
  });

  send({
    type: "ready",
    protocol: PROTOCOL,
    langCore: langCoreVersion(),
    library: lib.spec.id ?? path.basename(opts.library, ".json"),
    root: lib.spec.root ?? null,
    components: Object.keys(lib.spec.components),
  });

  const rl = readline.createInterface({ input: process.stdin, crlfDelay: Infinity });
  rl.on("line", (line) => {
    if (!line.trim()) return;
    let msg;
    try {
      msg = JSON.parse(line);
    } catch {
      log(`not JSON: ${line.slice(0, 120)}`);
      return;
    }
    session.handle(msg);
  });
  // stdin closed (buffer killed, Emacs exited, or the end of a piped script): end a stream fed
  // through stdin, let a replay or model answer finish, then stop.
  rl.on("close", () => {
    if (session.streaming && !session.producer) session.end();
    const stop = () => {
      if (session.streaming) return setTimeout(stop, 50);
      setTimeout(() => {
        session.close();
        process.exit(0);
      }, 20);
    };
    stop();
  });
}

main().catch((e) => {
  log(`fatal: ${e?.stack ?? e}`);
  process.exit(1);
});
