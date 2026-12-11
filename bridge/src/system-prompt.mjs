#!/usr/bin/env node
// rillbuf: an OpenUI Lang renderer for Emacs.
//
// Generate the model's system prompt from the LibrarySpec with lang-core's
// generateSystemPrompt, narrowed to the components rillbuf draws, so the model only uses
// what Emacs can show. `make system-prompt` asks Emacs for its renderers and writes
// examples/system-prompt.txt.
//
//   node bridge/src/system-prompt.mjs --components Stack,Card,... [--library LIB.json]
//                                     [--example FILE.oui ...] [--out FILE]
//
// Each --example is a complete program shown to the model; it may use only the components
// given, which is checked.
import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";
import { generateSystemPrompt } from "./core.mjs";

const here = path.dirname(fileURLToPath(import.meta.url));

/** react-ui components outside rillbuf.json that its group notes still mention. */
const OUTSIDE_NAMES = [
  "Modal", "EditableTable", "Chips", "ChipItem", "OptionCards", "OptionCard", "EntityList",
  "IconButton", "IconText", "Image",
];

/** Notes about Query and Mutation data, dropped while the prompt offers no tools. */
const TOOL_NOTE = /\bdata\.rows\b|\bQuery\b|\bMutation\(|\bresult\.(status|error)\b/;

/** Notes about react-ui components outside rillbuf.json that do not name them. */
const OUTSIDE_NOTE = /Save Changes|\{ id, values \}/;

/** Rules for drawing in a text terminal, after lang-core's own. */
export const TERMINAL_RULES = [
  "Use only the components listed under Component Signatures; any other component shows up as unsupported.",
  "In TextContent, Markdown is limited to **bold**, *italic*, `code`, [links](https://...), # headings and - bullets; MarkDownRenderer also draws fenced code blocks.",
  "The UI is drawn as text in an Emacs buffer, often in a terminal: 80 to 100 monospace columns, no images, no colors beyond a few faces. An Icon is drawn as one character.",
  "Keep rows narrow: at most 3 Cards side by side in a Stack with direction \"row\"; prefer a column for anything longer.",
  "Keep labels and texts short; a sentence or two per TextContent.",
  "Tables: at most 5 columns; long cell texts wrap. Charts are drawn with block characters: at most 12 labels and 3 series.",
  "Forms work: the reader fills in each field in Emacs, and a Button in the Form's buttons sends the values with @ToAssistant.",
];

const wordRe = (name) => new RegExp(`\\b${name}\\b`);

/** `signature` with `removed` component names taken out of its union types. */
export function pruneSignature(signature, removed) {
  let sig = signature;
  for (const name of removed) {
    sig = sig
      .replace(new RegExp(`\\s*\\|\\s*${name}\\b(?!\\()`, "g"), "")
      .replace(new RegExp(`\\b${name}\\b(?!\\()\\s*\\|\\s*`, "g"), "");
  }
  return sig;
}

/**
 * `spec` with only the components in `keep`: their signatures pruned, the groups narrowed,
 * and the notes that mention anything else dropped.
 */
export function narrowSpec(spec, keep, { toolCalls = false } = {}) {
  const kept = new Set(keep.filter((name) => spec.components[name]));
  const removed = Object.keys(spec.components).filter((name) => !kept.has(name));
  const unknown = [...removed, ...OUTSIDE_NAMES].map(wordRe);
  const components = {};
  for (const [name, c] of Object.entries(spec.components)) {
    if (kept.has(name)) components[name] = { ...c, signature: pruneSignature(c.signature, removed) };
  }
  const componentGroups = (spec.componentGroups ?? [])
    .map((g) => ({
      ...g,
      components: g.components.filter((name) => kept.has(name)),
      notes: (g.notes ?? []).filter(
        (note) =>
          !unknown.some((re) => re.test(note)) &&
          !OUTSIDE_NOTE.test(note) &&
          (toolCalls || !TOOL_NOTE.test(note)),
      ),
    }))
    .filter((g) => g.components.length);
  const { schema, ...rest } = spec;
  return { ...rest, components, componentGroups };
}

/** Component names a program calls that are not in `keep` (Action is a built-in). */
export function foreignComponents(program, keep) {
  // Text in strings is not code: "Time (s)" calls nothing.
  const code = program.replace(/"(?:[^"\\\n]|\\.)*"/g, '""');
  const names = new Set([...code.matchAll(/(?<![@\w$.])([A-Z][A-Za-z0-9]*)\s*\(/g)].map((m) => m[1]));
  return [...names].filter((name) => name !== "Action" && !keep.includes(name));
}

/** The system prompt for the components in `keep`, with `examples` (complete programs). */
export function systemPrompt(spec, keep, examples = []) {
  return generateSystemPrompt({
    library: narrowSpec(spec, keep),
    promptOptions: {
      toolCalls: false,
      bindings: true,
      builtinFunctions: true,
      additionalRules: TERMINAL_RULES,
      ...(examples.length ? { examples } : {}),
    },
  });
}

function main(argv) {
  let library = path.join(here, "../library/rillbuf.json");
  let components = null;
  let out = null;
  const examples = [];
  for (let i = 0; i < argv.length; i++) {
    if (argv[i] === "--library") library = argv[++i];
    else if (argv[i] === "--components") components = argv[++i];
    else if (argv[i] === "--out") out = argv[++i];
    else if (argv[i] === "--example") examples.push(argv[++i]);
    else {
      process.stderr.write("usage: system-prompt.mjs --components A,B,... [--library LIB.json] [--example FILE] [--out FILE]\n");
      process.exit(2);
    }
  }
  if (!components) {
    process.stderr.write("system-prompt.mjs: --components is required (make system-prompt passes Emacs's renderers)\n");
    process.exit(2);
  }
  const spec = JSON.parse(fs.readFileSync(library, "utf8"));
  const keep = components.split(",").map((s) => s.trim()).filter(Boolean);
  const missing = keep.filter((name) => !spec.components[name]);
  if (missing.length) process.stderr.write(`not in the library, skipped: ${missing.join(", ")}\n`);
  const programs = examples.map((file) => {
    const program = fs.readFileSync(file, "utf8").trim();
    const foreign = foreignComponents(program, keep);
    if (foreign.length) {
      process.stderr.write(`${file} uses components rillbuf does not draw: ${foreign.join(", ")}\n`);
      process.exit(1);
    }
    return program;
  });
  const text = systemPrompt(spec, keep, programs);
  if (out) fs.writeFileSync(out, text.endsWith("\n") ? text : text + "\n");
  else process.stdout.write(text.endsWith("\n") ? text : text + "\n");
}

if (process.argv[1] && path.resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  main(process.argv.slice(2));
}
