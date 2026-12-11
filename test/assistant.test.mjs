// rillbuf: an OpenUI Lang renderer for Emacs.
//
// `ask` against a local mock of DeepSeek's streaming chat API: the sidecar runs as Emacs
// starts it, with a key file of its own, so no real key or network is involved.
//   node --test test/assistant.test.mjs
import assert from "node:assert/strict";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { test } from "node:test";
import { loadConfig, parseEnvFile, redact, streamChat } from "../bridge/src/deepseek.mjs";
import { loadLibrary } from "../bridge/src/library.mjs";
import { Session } from "../bridge/src/session.mjs";
import { userMessage } from "../bridge/src/assistant.mjs";
import { MOCK_KEY as KEY, MOCK_PROGRAM, mockDeepSeek } from "./mock-deepseek.mjs";
import { startSidecar } from "./sidecar.mjs";

const PROGRAM = MOCK_PROGRAM;

/** A temp dir with a key file and a system prompt; `env` runs the sidecar against `url`. */
function setup(url, { key = KEY, mode = 0o600, keyFile = true } = {}) {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), "rillbuf-ask-"));
  const envFile = path.join(dir, "deepseek.env");
  if (keyFile) {
    fs.writeFileSync(envFile, `# test settings\nDEEPSEEK_API_KEY="${key}"\nDEEPSEEK_MODEL=mock-chat\nDEEPSEEK_BASE_URL=${url}\n`, { mode });
    fs.chmodSync(envFile, mode);
  }
  const systemPrompt = path.join(dir, "system-prompt.txt");
  fs.writeFileSync(systemPrompt, "SYSTEM PROMPT FOR TESTS\n");
  const env = { ...process.env, RILLBUF_DEEPSEEK_ENV: envFile };
  delete env.DEEPSEEK_API_KEY;
  delete env.DEEPSEEK_MODEL;
  delete env.DEEPSEEK_BASE_URL;
  if (!keyFile) env.DEEPSEEK_BASE_URL = url;
  return { dir, env, args: ["--system-prompt", systemPrompt, "--coalesce-ms", "10"], cleanup: () => fs.rmSync(dir, { recursive: true }) };
}

const isEnd = (m) => m.type === "stream" && m.status === "end";
const ends = (sc) => sc.all.filter(isEnd);

/** Wait for the `n`th stream end. */
const nthEnd = (sc, n) => sc.next(() => ends(sc).length >= n, 10000).then(() => ends(sc)[n - 1]);

/** Assert the key appears nowhere Emacs or the log could show it. */
function assertNoKey(sc) {
  for (const text of [sc.raw.join("\n"), sc.stderr()]) {
    assert.ok(!text.includes(KEY), "the key leaked");
    assert.ok(!text.includes(KEY.slice(-4)), "the key's tail leaked");
  }
}

test("settings: env file parsing and redaction", () => {
  assert.deepEqual(parseEnvFile(`# c\nexport DEEPSEEK_API_KEY='a b'\nDEEPSEEK_MODEL=x # note\nBAD LINE\n`), {
    DEEPSEEK_API_KEY: "a b",
    DEEPSEEK_MODEL: "x",
  });
  assert.equal(redact(`key ${KEY} and ****CRET and sk-other123456`, KEY), "key [redacted] and **** and sk-[redacted]");
  assert.equal(loadConfig({ RILLBUF_DEEPSEEK_ENV: "/nonexistent/deepseek.env" }).apiKey, null);
  assert.equal(
    userMessage({ prompt: "Send", context: { id: 4 }, formState: { f: { email: "a@b.co" } } }),
    'Send\n\nContext: {"id":4}\n\nForm state: {"f":{"email":"a@b.co"}}',
  );
  assert.equal(userMessage({ prompt: "Hi", context: {}, formState: null }), "Hi");
});

test("a response without a body fails with a safe message", async () => {
  const config = { apiKey: KEY, model: "m", baseUrl: "http://127.0.0.1:9", file: "x" };
  await assert.rejects(
    streamChat({ config, messages: [], fetchImpl: async () => ({ ok: true, status: 200, body: null }) }),
    (e) => e.message === "DeepSeek answered 200 with an empty body",
  );
});

test("cancel clears the thinking timer", async () => {
  const lib = loadLibrary(path.join(import.meta.dirname, "../bridge/library/rillbuf.json"));
  const sent = [];
  const session = new Session({ lib, send: (m) => sent.push(m), coalesceMs: 0 });
  session.startProducer("ask");
  session.think(10);
  session.think(5);
  assert.ok(session.thinkingTimer, "a second count waits for the throttle");
  session.cancel();
  assert.equal(session.thinkingTimer, null);
  await new Promise((r) => setTimeout(r, 250));
  assert.equal(sent.filter((m) => m.type === "thinking").length, 1, "nothing is sent after the cancel");
  session.close();
});

test("ask streams the model's answer into frames", async () => {
  const api = await mockDeepSeek();
  const s = setup(api.url);
  const sc = startSidecar(s.args, { env: s.env });
  try {
    sc.send({ type: "ask", prompt: "Show my inbox" });
    const end = await nthEnd(sc, 1);
    const start = sc.all.find((m) => m.type === "stream" && m.status === "start");
    assert.equal(start.source, "ask");
    assert.equal(start.model, "mock-chat");
    assert.equal(end.program, PROGRAM);
    assert.equal(end.finishReason, "stop");
    const frames = sc.all.filter((m) => m.type === "frame");
    assert.ok(frames.filter((f) => f.streaming).length >= 2, "the answer should grow over several frames");
    const last = frames.at(-1);
    assert.equal(last.streaming, false);
    assert.equal(last.root.$component, "Stack");
    assert.deepEqual(last.errors, []);
    const [req] = api.requests;
    assert.equal(req.url, "/chat/completions");
    assert.equal(req.body.stream, true);
    assert.equal(req.body.model, "mock-chat");
    assert.deepEqual(req.body.messages, [
      { role: "system", content: "SYSTEM PROMPT FOR TESTS\n" },
      { role: "user", content: "Show my inbox" },
    ]);
    assertNoKey(sc);
  } finally {
    await sc.close();
    await api.close();
    s.cleanup();
  }
});

test("a follow-up carries the conversation, the context and the form state", async () => {
  const api = await mockDeepSeek();
  const s = setup(api.url);
  const sc = startSidecar(s.args, { env: s.env });
  try {
    sc.send({ type: "ask", prompt: "Show my inbox" });
    await nthEnd(sc, 1);
    sc.send({ type: "ask", prompt: "Open the flagged ones", context: { tab: "flagged" }, formState: { f: { q: "x" } } });
    await nthEnd(sc, 2);
    assert.deepEqual(
      api.requests[1].body.messages.map((m) => m.role),
      ["system", "user", "assistant", "user"],
    );
    assert.equal(api.requests[1].body.messages[2].content, PROGRAM);
    assert.equal(
      api.requests[1].body.messages[3].content,
      'Open the flagged ones\n\nContext: {"tab":"flagged"}\n\nForm state: {"f":{"q":"x"}}',
    );
  } finally {
    await sc.close();
    await api.close();
    s.cleanup();
  }
});

test("an API error is shown without the key, even when the API echoes it", async () => {
  const api = await mockDeepSeek();
  const s = setup(api.url, { key: KEY + "-wrong" });
  const sc = startSidecar(s.args, { env: s.env });
  try {
    sc.send({ type: "ask", prompt: "Show my inbox" });
    const end = await nthEnd(sc, 1);
    assert.equal(end.failed, true);
    const error = sc.all.find((m) => m.type === "stream" && m.status === "error");
    assert.match(error.message, /DeepSeek answered 401/);
    assert.ok(!error.message.includes("-wrong"));
    assertNoKey(sc);
  } finally {
    await sc.close();
    await api.close();
    s.cleanup();
  }
});

test("without a key the answer fails and says where the key goes", async () => {
  const api = await mockDeepSeek();
  const s = setup(api.url, { keyFile: false });
  const sc = startSidecar(s.args, { env: s.env });
  try {
    sc.send({ type: "ask", prompt: "Show my inbox" });
    const end = await nthEnd(sc, 1);
    assert.equal(end.failed, true);
    const error = sc.all.find((m) => m.type === "stream" && m.status === "error");
    assert.match(error.message, /no DeepSeek key: put DEEPSEEK_API_KEY=\.\.\. in .*deepseek\.env/);
    assert.equal(api.requests.length, 0);
  } finally {
    await sc.close();
    await api.close();
    s.cleanup();
  }
});

test("a key file others can read gets a warning, not its contents", async () => {
  const api = await mockDeepSeek();
  const s = setup(api.url, { mode: 0o644 });
  const sc = startSidecar(s.args, { env: s.env });
  try {
    sc.send({ type: "ask", prompt: "Show my inbox" });
    await nthEnd(sc, 1);
    assert.match(sc.stderr(), /can be read by other users: chmod 600 it/);
    assertNoKey(sc);
  } finally {
    await sc.close();
    await api.close();
    s.cleanup();
  }
});

test("reasoning shows as a count, is recorded as a count, and replays", async () => {
  const api = await mockDeepSeek({ thinking: 4 });
  const s = setup(api.url);
  const record = path.join(s.dir, "thinking.jsonl");
  const sc = startSidecar(s.args, { env: s.env });
  try {
    sc.send({ type: "ask", prompt: "Show my inbox", record });
    await nthEnd(sc, 1);
    const thinking = sc.all.filter((m) => m.type === "thinking");
    assert.ok(thinking.length >= 1, "thinking progress should be sent");
    assert.equal(thinking.at(-1).chars, "secret reasoning 0 ".length * 4);
    const firstFrame = sc.all.findIndex((m) => m.type === "frame" && m.root);
    assert.ok(sc.all.indexOf(thinking[0]) < firstFrame, "thinking comes before the answer");
    const saved = fs.readFileSync(record, "utf8");
    assert.ok(!saved.includes("secret reasoning"), "the reasoning text is not recorded");
    assert.equal(saved.trim().split("\n").filter((l) => JSON.parse(l).thinking).length, 4);
    sc.send({ type: "replay", path: record, speed: 4 });
    await nthEnd(sc, 2);
    const stream2 = ends(sc)[1].stream;
    assert.ok(sc.all.some((m) => m.type === "thinking" && m.stream === stream2), "a replay shows the thinking too");
    assert.equal(ends(sc)[1].program, PROGRAM);
  } finally {
    await sc.close();
    await api.close();
    s.cleanup();
  }
});

test("cancel stops the request and keeps what arrived", async () => {
  const api = await mockDeepSeek({ pieceChars: 3, delayMs: 30 });
  const s = setup(api.url);
  const sc = startSidecar(s.args, { env: s.env });
  try {
    sc.send({ type: "ask", prompt: "Show my inbox" });
    await sc.next((m) => m.type === "frame" && m.streaming && m.root);
    sc.send({ type: "cancel" });
    const end = await nthEnd(sc, 1);
    assert.equal(end.cancelled, true);
    assert.ok(end.program.length > 0 && end.program.length < PROGRAM.length);
    await new Promise((r) => setTimeout(r, 100));
    assert.equal(api.requests[0].aborted, true, "the HTTP request should be closed");
  } finally {
    await sc.close();
    await api.close();
    s.cleanup();
  }
});

test("a recorded answer replays, and a follow-up after the replay knows it", async () => {
  const api = await mockDeepSeek();
  const s = setup(api.url);
  const record = path.join(s.dir, "streams", "inbox.jsonl");
  const sc = startSidecar(s.args, { env: s.env });
  try {
    sc.send({ type: "ask", prompt: "Show my inbox", record });
    await nthEnd(sc, 1);
    const lines = fs.readFileSync(record, "utf8").trim().split("\n").map((l) => JSON.parse(l));
    assert.equal(lines[0].rillbuf, "stream");
    assert.equal(lines[0].prompt, "Show my inbox");
    assert.equal(lines[0].model, "mock-chat");
    assert.equal(lines.slice(1).map((l) => l.text).join(""), PROGRAM);
    assert.ok(lines.slice(1).every((l) => typeof l.delay === "number"));
    assert.ok(!fs.readFileSync(record, "utf8").includes(KEY));
  } finally {
    await sc.close();
  }
  // A new sidecar (a new buffer): replay the recording, then follow up.
  const sc2 = startSidecar(s.args, { env: s.env });
  try {
    sc2.send({ type: "replay", path: record, speed: 50 });
    const end = await nthEnd(sc2, 1);
    assert.equal(end.program, PROGRAM);
    sc2.send({ type: "ask", prompt: "Only the flagged ones" });
    await nthEnd(sc2, 2);
    assert.deepEqual(api.requests.at(-1).body.messages.slice(1), [
      { role: "user", content: "Show my inbox" },
      { role: "assistant", content: PROGRAM },
      { role: "user", content: "Only the flagged ones" },
    ]);
  } finally {
    await sc2.close();
    await api.close();
    s.cleanup();
  }
});
