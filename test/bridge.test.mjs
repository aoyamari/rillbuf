// rillbuf: an OpenUI Lang renderer for Emacs.
//
// Protocol v1 tests: spawn the sidecar the way Emacs does and talk JSON lines over stdio.
//   node --test test/bridge.test.mjs
import assert from "node:assert/strict";
import { spawn } from "node:child_process";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { test } from "node:test";
import { fileURLToPath } from "node:url";

const here = path.dirname(fileURLToPath(import.meta.url));
const SIDECAR = path.join(here, "../bridge/src/index.mjs");

/** A running sidecar: `send(cmd)`, `next(pred)` waits for a matching message, `all` holds them. */
function startSidecar(args = []) {
  const child = spawn(process.execPath, [SIDECAR, ...args], { stdio: ["pipe", "pipe", "pipe"] });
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

const isFrame = (stream) => (m) => m.type === "frame" && m.stream === stream;
const isEnd = (stream) => (m) => m.type === "stream" && m.stream === stream && m.status === "end";

/** Find the node with `key` in a wire tree. */
function findNode(w, key) {
  if (!w || typeof w !== "object") return null;
  if (Array.isArray(w)) {
    for (const x of w) {
      const hit = findNode(x, key);
      if (hit) return hit;
    }
    return null;
  }
  if (w.key === key) return w;
  return findNode(w.props ?? Object.values(w), key);
}

const TICKETS = `root = Stack([header, kpis, actions])
header = CardHeader("Support tickets", "Today")
kpis = Stack([openCard], "row")
openCard = Card([TextContent("Open", "small"), TextContent("" + @Count(@Filter(tickets.rows, "status", "==", "open")), "large-heavy")])
actions = Buttons([docs, ask])
docs = Button("Docs", @OpenUrl("https://www.openui.com"))
ask = Button("Explain", @ToAssistant("Explain the open tickets"))
tickets = Query("list_tickets", {}, {rows: []})
`;

test("ready comes first and names the library", async () => {
  const s = startSidecar();
  const ready = await s.next((m) => m.type === "ready");
  assert.equal(s.all[0].type, "ready");
  assert.equal(ready.protocol, 1);
  assert.equal(ready.langCore, "1.3.0");
  assert.equal(ready.library, "rillbuf");
  assert.ok(ready.components.includes("Card"));
  await s.close();
});

test("replay streams coalesced frames, then one final frame and the end", async () => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), "rillbuf-test-"));
  const file = path.join(dir, "tickets.oui");
  fs.writeFileSync(file, TICKETS);
  const s = startSidecar(["--coalesce-ms", "40"]);
  await s.next((m) => m.type === "ready");
  // 8 chars every 5 ms: about 75 chunks in ~0.4 s.
  s.send({ type: "replay", path: file, chunkChars: 8, delayMs: 5 });
  const end = await s.next(isEnd(1), 10000);
  const frames = s.all.filter(isFrame(1));
  const chunks = Math.ceil(TICKETS.length / 8);
  assert.ok(frames.length >= 3, `progressive: ${frames.length} frames`);
  assert.ok(frames.length < chunks, `coalesced: ${frames.length} frames for ${chunks} chunks`);
  assert.deepEqual(frames.map((f) => f.seq), [...frames.map((f) => f.seq)].sort((a, b) => a - b));
  const mid = frames.slice(0, -1);
  assert.ok(mid.every((f) => f.streaming && f.errors.length === 0), "no errors mid-stream");
  assert.equal(frames.at(-1).streaming, false);
  assert.equal(end.program, TICKETS);
  // The final frame comes before the end message.
  assert.ok(s.all.indexOf(frames.at(-1)) < s.all.indexOf(end));
  await s.close();
  fs.rmSync(dir, { recursive: true });
});

test("tool_call round trip feeds the query result into the next frame", async () => {
  const s = startSidecar();
  await s.next((m) => m.type === "ready");
  s.send({ type: "tools", names: ["list_tickets"] });
  s.send({ type: "load", text: TICKETS });
  const call = await s.next((m) => m.type === "tool_call");
  assert.equal(call.tool, "list_tickets");
  s.send({
    type: "tool_result",
    id: call.id,
    result: { rows: [{ status: "open" }, { status: "open" }, { status: "closed" }] },
  });
  const frame = await s.next((m) => {
    if (m.type !== "frame") return false;
    const count = findNode(m.root, "root/kpis/openCard/openCard.1");
    return count?.props.text === "2";
  });
  assert.equal(frame.streaming, false);
  await s.close();
});

test("a Button click sends the host event; actions wait while streaming", async () => {
  const s = startSidecar();
  await s.next((m) => m.type === "ready");
  s.send({ type: "load", text: TICKETS, streaming: true });
  await s.next(isFrame(1));
  s.send({ type: "action", key: "root/actions/docs" });
  s.send({ type: "end" });
  await s.next(isEnd(1));
  s.send({ type: "action", key: "root/actions/docs" });
  s.send({ type: "action", key: "root/actions/ask" });
  await s.next((m) => m.type === "event" && m.event.type === "continue_conversation");
  const events = s.all.filter((m) => m.type === "event").map((m) => m.event);
  assert.equal(events.length, 2, "the click while streaming did nothing");
  assert.equal(events[0].type, "open_url");
  assert.equal(events[0].params.url, "https://www.openui.com");
  assert.equal(events[1].humanFriendlyMessage, "Explain the open tickets");
  await s.close();
});

test("input updates a bound field and everything that reads it", async () => {
  const s = startSidecar();
  await s.next((m) => m.type === "ready");
  s.send({
    type: "load",
    text: `$q = "hi"
root = Stack([search, TextContent("You typed: " + $q)])
search = Input("search", "Search", "text", null, $q)
`,
  });
  const first = await s.next(isEnd(1));
  assert.ok(first);
  let frame = s.all.filter(isFrame(1)).at(-1);
  const field = findNode(frame.root, "root/search").field;
  assert.deepEqual(field, { name: "search", form: null, binding: "$q", value: "hi" });
  s.send({ type: "input", key: "root/search", value: "late" });
  frame = await s.next((m) => m.type === "frame" && findNode(m.root, "root/search")?.field.value === "late");
  assert.equal(findNode(frame.root, "root/root.0").props.text, "You typed: late");
  await s.close();
});

test("cancel ends a replay early and says so", async () => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), "rillbuf-test-"));
  const file = path.join(dir, "slow.oui");
  fs.writeFileSync(file, TICKETS);
  const s = startSidecar();
  await s.next((m) => m.type === "ready");
  s.send({ type: "replay", path: file, chunkChars: 4, delayMs: 20 });
  await s.next(isFrame(1));
  s.send({ type: "cancel" });
  const end = await s.next(isEnd(1));
  assert.equal(end.cancelled, true);
  assert.ok(end.program.length < TICKETS.length);
  await s.close();
  fs.rmSync(dir, { recursive: true });
});

test("errors are held until the end of the stream", async () => {
  const s = startSidecar();
  await s.next((m) => m.type === "ready");
  s.send({ type: "chunk", text: 'root = Stack([chart])\nchart = FooChart("x")\n' });
  await s.next(isFrame(1));
  s.send({ type: "end" });
  await s.next(isEnd(1));
  const frames = s.all.filter(isFrame(1));
  assert.ok(frames.slice(0, -1).every((f) => f.errors.length === 0));
  assert.deepEqual(
    frames.at(-1).errors.map((e) => e.code),
    ["unknown-component"],
  );
  await s.close();
});
