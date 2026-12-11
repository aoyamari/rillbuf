#!/usr/bin/env node
// rillbuf: an OpenUI Lang renderer for Emacs.
//
// M0 spike: feed an OpenUI Lang program to the official streaming parser one chunk
// at a time and print the parsed tree after every chunk.
//
//   node src/spike.mjs FILE.oui [--chunk N] [--library LIB.json]
//   node src/spike.mjs chunks.json            (a JSON array of chunks, as in the fixtures)
//
// Without --chunk, a .oui file is split into lines. LIB.json is a LibrarySpec
// (the `schema` and `root` fields are used).
import fs from "node:fs";
import path from "node:path";
import { createStreamingParser } from "@openuidev/lang-core";

const args = process.argv.slice(2);
const opt = (name, fallback) => {
  const i = args.indexOf(name);
  if (i < 0) return fallback;
  const [, value] = args.splice(i, 2);
  return value;
};
const ref = process.env.OPENUI_REF ?? "/tmp/openui-ref";
const libraryPath = opt("--library", path.join(ref, "spec/fixtures/1.0/library.json"));
const chunkSize = Number(opt("--chunk", "0"));
const file = args[0];
if (!file) {
  console.error("usage: spike.mjs FILE.oui|chunks.json [--chunk N] [--library LIB.json]");
  process.exit(2);
}

const spec = JSON.parse(fs.readFileSync(libraryPath, "utf8"));
const text = fs.readFileSync(file, "utf8");
let chunks;
if (file.endsWith(".json")) chunks = JSON.parse(text);
else if (chunkSize > 0) {
  chunks = [];
  for (let i = 0; i < text.length; i += chunkSize) chunks.push(text.slice(i, i + chunkSize));
} else chunks = text.split(/(?<=\n)/);

/** One line per element: type, statement id, scalar props; children indented. */
function show(value, depth = 0, label = "") {
  const pad = "  ".repeat(depth);
  if (Array.isArray(value)) {
    value.forEach((v) => show(v, depth, label));
    return;
  }
  if (!value || typeof value !== "object" || value.type !== "element") return;
  const scalars = [];
  const nested = [];
  for (const [k, v] of Object.entries(value.props)) {
    if (v && typeof v === "object" && (v.type === "element" || Array.isArray(v))) nested.push([k, v]);
    else scalars.push(`${k}=${JSON.stringify(v)}`);
  }
  const id = value.statementId ?? value.componentId ?? "-";
  const flag = value.partial ? " (partial)" : "";
  console.log(`${pad}${label}${value.typeName} #${id}${flag} ${scalars.join(" ")}`.trimEnd());
  for (const [k, v] of nested) show(v, depth + 1, `${k}: `);
}

const parser = createStreamingParser(spec.schema, spec.root);
chunks.forEach((chunk, i) => {
  const last = i === chunks.length - 1;
  const result = parser.push(chunk, last);
  const { incomplete, unresolved, orphaned, errors } = result.meta;
  console.log(`── chunk ${i + 1}/${chunks.length}${last ? " (end of stream)" : ""}: ${JSON.stringify(chunk)}`);
  console.log(
    `   incomplete=${incomplete} unresolved=[${unresolved}] orphans=[${orphaned}] errors=${errors.length}`,
  );
  if (result.root) show(result.root, 1);
  else console.log("   (no root yet)");
});
