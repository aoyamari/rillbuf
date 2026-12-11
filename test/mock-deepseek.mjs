// rillbuf: an OpenUI Lang renderer for Emacs.
//
// A local mock of DeepSeek's streaming chat API, for tests: no real key, no network.
//
// As a program (for the ERT tests): node test/mock-deepseek.mjs [--program FILE ...]
// prints {"url": ..., "key": ...} on stdout, then serves until stdin closes. Each request's
// body is printed as a JSON line {"request": ...} on stdout.
import fs from "node:fs";
import http from "node:http";
import path from "node:path";
import { fileURLToPath } from "node:url";

export const MOCK_KEY = "sk-test-0123456789abcdefSECRET";
export const MOCK_PROGRAM = `root = Stack([title, kpis])
title = CardHeader("Inbox", "today")
kpis = Stack([Card([TextContent("Unread"), TextContent("4", "large-heavy")]), Card([TextContent("Flagged"), TextContent("2", "large-heavy")])], "row")
`;

/**
 * A mock of POST /chat/completions on a free local port. Request n gets programs[n] (the
 * last one repeats), streamed in `pieceChars` pieces. `requests` holds each request.
 */
export async function mockDeepSeek({ programs = [MOCK_PROGRAM], pieceChars = 7, delayMs = 3, key = MOCK_KEY, thinking = 0 } = {}) {
  const requests = [];
  const server = http.createServer((req, res) => {
    let body = "";
    req.on("data", (d) => (body += d));
    req.on("end", async () => {
      const request = { url: req.url, auth: req.headers.authorization, body: JSON.parse(body || "{}"), aborted: false };
      requests.push(request);
      res.on("close", () => {
        if (!res.writableFinished) request.aborted = true;
      });
      const program = programs[Math.min(requests.length - 1, programs.length - 1)];
      if (req.headers.authorization !== `Bearer ${key}`) {
        // Real APIs echo (part of) the key back; the mock echoes all of it.
        res.writeHead(401, { "content-type": "application/json" });
        res.end(JSON.stringify({ error: { message: `Authentication Fails, Your api key: ****${key.slice(-4)} is invalid (${req.headers.authorization})` } }));
        return;
      }
      res.writeHead(200, { "content-type": "text/event-stream" });
      res.write(": keep-alive\n\n");
      const send = (o) => res.write(`data: ${JSON.stringify(o)}\n\n`);
      // A reasoning model thinks first; both field names, as some providers send.
      for (let i = 0; i < thinking; i++) {
        const thought = `secret reasoning ${i} `;
        send({ model: "mock-chat", choices: [{ index: 0, delta: { reasoning_content: thought, reasoning: thought } }] });
        await new Promise((r) => setTimeout(r, 120));
      }
      for (let i = 0; i < program.length; i += pieceChars) {
        if (res.destroyed) return;
        send({ model: "mock-chat", choices: [{ index: 0, delta: { content: program.slice(i, i + pieceChars) } }] });
        await new Promise((r) => setTimeout(r, delayMs));
      }
      send({ model: "mock-chat", choices: [{ index: 0, delta: {}, finish_reason: "stop" }], usage: { total_tokens: 42 } });
      res.end("data: [DONE]\n\n");
    });
  });
  await new Promise((r) => server.listen(0, "127.0.0.1", r));
  const url = `http://127.0.0.1:${server.address().port}`;
  return { url, requests, close: () => new Promise((r) => server.close(r)) };
}

if (process.argv[1] && path.resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  const programs = [];
  let thinking = 0;
  for (let i = 2; i < process.argv.length; i++) {
    if (process.argv[i] === "--program") programs.push(fs.readFileSync(process.argv[++i], "utf8"));
    else if (process.argv[i] === "--thinking") thinking = Number(process.argv[++i]);
  }
  const api = await mockDeepSeek({ thinking, ...(programs.length ? { programs } : {}) });
  let reported = 0;
  const report = setInterval(() => {
    while (reported < api.requests.length) {
      process.stdout.write(JSON.stringify({ request: api.requests[reported++].body }) + "\n");
    }
  }, 20);
  process.stdout.write(JSON.stringify({ url: api.url, key: MOCK_KEY }) + "\n");
  process.stdin.resume();
  process.stdin.on("end", async () => {
    clearInterval(report);
    await api.close();
    process.exit(0);
  });
}
