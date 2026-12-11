#!/usr/bin/env node
// rillbuf: an OpenUI Lang renderer for Emacs.
//
// Program-level conformance (level 1) for spec/fixtures/1.0, run through the rillbuf bridge:
// every case goes through a bridge Session (the same code the sidecar runs for Emacs), and the
// canonical result is read from the frames it sends. Fixtures and rules:
// https://github.com/thesysdev/openui/tree/main/spec/fixtures/1.0 (MIT), fetched, not vendored.
//
//   node test/conformance.mjs [--json REPORT.json] [--verbose]
//   OPENUI_FIXTURES=/path/to/spec/fixtures/1.0   (default: $OPENUI_REF/spec/fixtures/1.0)
//
// Prints one line per failing case and the summary lines "Parse: X/N" (program cases) and
// "Bridge interactions: X/N" (interactions.json replayed through the bridge's action, input
// and tool_call paths, with no UI; the rendered check runs in Emacs, test/).
import fs from "node:fs";
import path from "node:path";
import { isDeepStrictEqual } from "node:util";
import { fileURLToPath } from "node:url";

const here = path.dirname(fileURLToPath(import.meta.url));
const bridge = path.join(here, "../bridge");
// lang-core through the bridge, so both share one module instance.
const { jsonToOpenUI, mergeStatements, parseStructuredRules, validate } = await import(
  path.join(bridge, "src/core.mjs")
);
const { loadLibrary } = await import(path.join(bridge, "src/library.mjs"));
const { Session } = await import(path.join(bridge, "src/session.mjs"));
const { canonical } = await import(path.join(bridge, "src/wire.mjs"));

const args = process.argv.slice(2);
const verbose = args.includes("--verbose");
const jsonOut = args.includes("--json") ? args[args.indexOf("--json") + 1] : null;
const FIXTURES = path.resolve(
  process.env.OPENUI_FIXTURES ??
    path.join(process.env.OPENUI_REF ?? "/tmp/openui-ref", "spec/fixtures/1.0"),
);
if (!fs.existsSync(path.join(FIXTURES, "library.json"))) {
  console.error(`no fixtures at ${FIXTURES} (run: make ref)`);
  process.exit(2);
}

const read = (...p) => fs.readFileSync(path.join(FIXTURES, ...p), "utf8");
const dirs = (...p) =>
  fs
    .readdirSync(path.join(FIXTURES, ...p), { withFileTypes: true })
    .filter((d) => d.isDirectory())
    .map((d) => d.name)
    .sort();

// The test library's custom function, which a client supplies (fixtures README).
const lib = loadLibrary(path.join(FIXTURES, "library.json"), {
  functions: { Upper: ({ text }) => String(text ?? "").toUpperCase() },
});

const json = (v) => (v === undefined ? null : JSON.parse(JSON.stringify(v)));
const same = (a, b) => isDeepStrictEqual(json(a), json(b));

// ─── Running the bridge ───

/** Let the runtime's re-renders (store and query notifications) run to the end. */
async function settle() {
  for (let k = 0; k < 5; k++) await new Promise((r) => setTimeout(r, 0));
}

/**
 * Feed `chunks` to a fresh session, end the stream, settle, and return the last frame,
 * the session (still open: the caller closes it) and every frame sent.
 */
async function runBridge(chunks) {
  const frames = [];
  const session = new Session({
    lib,
    coalesceMs: 0,
    send: (m) => m.type === "frame" && frames.push(m),
    log: (l) => verbose && console.error(`  bridge: ${l}`),
  });
  // One frame per chunk, as a real stream gives (coalescing is off here).
  for (const c of chunks) {
    session.chunk(c);
    if (chunks.length > 1) await settle();
  }
  session.end();
  await settle();
  return { frame: frames.at(-1), session, frames };
}

/** Streaming quality: no error before the stream ends, and the last frame ends it. */
function streamDiffs(frames) {
  const diffs = [];
  const mid = frames.filter((f) => f.streaming);
  if (mid.some((f) => f.errors.length)) diffs.push("an error was shown before the stream ended");
  if (frames.at(-1)?.streaming !== false) diffs.push("the last frame is still streaming");
  return diffs;
}

/** The canonical result of Appendix B from what the bridge sent. */
function canonicalOf({ frame, session }) {
  const parse = session.runtime.getParseResult();
  const errors = frame.errors;
  return {
    root: canonical(frame.root),
    errors: errors.map(({ code, statementId }) => ({ code, statementId })),
    errorObjects: errors,
    unresolved: frame.meta.unresolved,
    orphans: frame.meta.orphans,
    incomplete: frame.meta.incomplete,
    state: json(parse?.stateDeclarations ?? {}),
  };
}

// ─── Comparison (fixtures README, "Comparison") ───

/** Each expected entry claims one actual entry that agrees on the keys it lists. */
function claims(expected, actual) {
  const pool = [...actual];
  return [...expected]
    .sort((a, b) => Object.keys(b).length - Object.keys(a).length)
    .every((e) => {
      const i = pool.findIndex((a) => Object.entries(e).every(([k, v]) => same(v, a[k] ?? null)));
      return i !== -1 && pool.splice(i, 1).length === 1;
    });
}
const asSet = (xs) => (Array.isArray(xs) ? [...new Set(xs)].sort() : xs);
const COMPARE = {
  root: same,
  errors: (w, g) => w.length === g.length && claims(w, g),
  unresolved: (w, g) => same(asSet(w), asSet(g)),
  orphans: (w, g) => same(asSet(w), asSet(g)),
  incomplete: same,
  state: same,
  statements: same,
  errorObjects: (w, g) => claims(w, g),
};
const OPTIONAL = ["state", "statements", "errorObjects"];

async function check(id, expected, chunks, statements) {
  const run = await runBridge(chunks);
  try {
    const actual = { ...canonicalOf(run), statements };
    const diffs = Object.entries(COMPARE)
      .filter(([k, ok]) => (k in expected || !OPTIONAL.includes(k)) && !ok(expected[k], actual[k]))
      .map(([k]) => `${k}: expected ${JSON.stringify(expected[k])}, got ${JSON.stringify(actual[k])}`);
    diffs.push(...streamDiffs(run.frames));

    if (id.includes("-roundtrip-") && run.session.out?.tree.root) {
      const text = jsonToOpenUI(run.session.out.tree.root, lib.library);
      const again = await runBridge([text]);
      const root = canonical(again.frame.root);
      again.session.close();
      if (!same(root, expected.root))
        diffs.push(`roundtrip: ${JSON.stringify(text)} parses to ${JSON.stringify(root)}`);
    }
    return diffs;
  } finally {
    run.session.close();
  }
}

// ─── Cases ───

async function runProgram(id, files) {
  const expected = JSON.parse(files["expected.json"]);
  if (files["chunks.json"]) {
    // Streamed chunk by chunk, and as one batch: both must match (streaming equals parsing).
    const chunks = JSON.parse(files["chunks.json"]);
    return [
      ...(await check(id, expected, chunks)).map((d) => `streamed ${d}`),
      ...(await check(id, expected, [chunks.join("")])).map((d) => `batch ${d}`),
    ];
  }
  const patch = files["patch.oui"];
  if (patch === undefined) return check(id, expected, [files["input.oui"]]);
  const merged = mergeStatements(files["input.oui"], patch);
  const statements = merged.split("\n").flatMap((l) => /^(\$?\w+)\s*=(?!=)/.exec(l)?.[1] ?? []);
  return check(id, expected, [merged], statements);
}

/** Validation rules (language.md, section 5.4), checked with the runtime's validator. */
function runValidation(files) {
  const { cases } = JSON.parse(files["validation.json"]);
  return cases.flatMap(({ rules, value, valid }, i) => {
    const error = validate(value, parseStructuredRules(rules));
    if ((error === undefined) === valid) return [];
    return [`case ${i} ${JSON.stringify(rules)} ${JSON.stringify(value)}: got ${JSON.stringify(error)}`];
  });
}

// ─── Interaction cases (level 2), through the bridge's action, input and tool_call paths ───

/** The key of the first rendered node of statement `id`. */
function keyOfStatement(session, id) {
  for (const [key, { node }] of session.index) if (node.statementId === id) return key;
  return null;
}

async function runInteractions(program, { interactions: steps, expected }) {
  const events = [];
  const toolCalls = [];
  const tools = {};
  let session = null;
  const send = (m) => {
    if (m.type === "event") events.push(m.event);
    if (m.type === "tool_call") {
      // Emacs's side of tool_call: answer with what the tool returns now.
      toolCalls.push({ tool: m.tool, args: json(m.args) });
      queueMicrotask(() => session.toolResult(m.id, json(tools[m.tool])));
    }
  };
  session = new Session({ lib, send, coalesceMs: 0, log: (l) => verbose && console.error(`  bridge: ${l}`) });
  const diffs = [];
  try {
    // Tool steps before the first user step apply before the program mounts.
    let i = 0;
    for (; i < steps.length && "tool" in steps[i]; i++) tools[steps[i].tool] = steps[i].result;
    session.setTools(Object.keys(tools));
    session.load(program, false);
    await settle();
    for (; i < steps.length; i++) {
      const s = steps[i];
      if ("tool" in s) {
        tools[s.tool] = s.result;
        session.setTools(Object.keys(tools));
        continue;
      }
      const [id, text] = "type" in s ? s.type : [s.click, ""];
      const key = keyOfStatement(session, id);
      if (!key) {
        diffs.push(`step ${i}: nothing rendered for ${id}`);
        break;
      }
      if ("type" in s) session.input(key, text);
      else await session.action(key, "action");
      await settle();
    }
    // Each expected event is compared on the keys it lists; null means absent or null.
    const want = expected.events ?? [];
    const eventsOk =
      want.length === events.length &&
      want.every((w, k) => Object.entries(w).every(([key, v]) => same(v, events[k][key] ?? null)));
    if (!eventsOk) diffs.push(`events: expected ${JSON.stringify(want)}, got ${JSON.stringify(events)}`);
    for (const [key, v] of Object.entries(expected.state ?? {})) {
      const got = session.out?.view.store.get(key);
      if (!same(v, got)) diffs.push(`state ${key}: expected ${JSON.stringify(v)}, got ${JSON.stringify(got)}`);
    }
    // Consecutive identical calls count once.
    const calls = toolCalls.filter((c, k) => k === 0 || !same(c, toolCalls[k - 1]));
    if (expected.toolCalls && !same(expected.toolCalls, calls))
      diffs.push(`toolCalls: expected ${JSON.stringify(expected.toolCalls)}, got ${JSON.stringify(calls)}`);
  } finally {
    session.close();
  }
  return diffs;
}

// ─── Main ───

// lang-core warns on stderr about some recovered input (e.g. an inline Query); keep the
// report readable unless --verbose.
if (!verbose) console.warn = () => {};

const report = (results, id, diffs) => {
  results[id] = diffs.length ? { status: "fail", diffs } : { status: "pass" };
  if (diffs.length) {
    console.log(`FAIL ${id}`);
    for (const d of diffs) console.log(`     ${d}`);
  } else if (verbose) console.log(`ok   ${id}`);
  return diffs.length ? 0 : 1;
};

const program = { pass: 0, total: 0, results: {} };
const interactions = { pass: 0, total: 0, results: {} };
for (const area of dirs()) {
  for (const name of dirs(area)) {
    const id = `${area}/${name}`;
    const files = Object.fromEntries(
      fs.readdirSync(path.join(FIXTURES, id)).map((f) => [f, read(id, f)]),
    );
    const attempt = async (fn) => {
      try {
        return await fn();
      } catch (e) {
        return [`crashed: ${e?.stack ?? e}`];
      }
    };
    program.total += 1;
    program.pass += report(
      program.results,
      id,
      await attempt(() => (files["validation.json"] ? runValidation(files) : runProgram(id, files))),
    );
    if (files["interactions.json"]) {
      interactions.total += 1;
      interactions.pass += report(
        interactions.results,
        `${id}#interactions`,
        await attempt(() => runInteractions(files["input.oui"], JSON.parse(files["interactions.json"]))),
      );
    }
  }
}

if (jsonOut) fs.writeFileSync(jsonOut, JSON.stringify({ program, interactions }, null, 2) + "\n");
console.log(`Parse: ${program.pass}/${program.total}`);
console.log(`Bridge interactions: ${interactions.pass}/${interactions.total}`);
process.exitCode = program.pass === program.total && interactions.pass === interactions.total ? 0 : 1;
