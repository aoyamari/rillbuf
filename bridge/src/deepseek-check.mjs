#!/usr/bin/env node
// rillbuf: an OpenUI Lang renderer for Emacs.
//
// Check the DeepSeek settings: where the key comes from (never the key), which models it
// can use (GET /models), and a one-token chat call with the configured model.
//   node bridge/src/deepseek-check.mjs        (scripts/deepseek-check)
import { listModels, loadConfig, redact, streamChat } from "./deepseek.mjs";

const config = loadConfig();
for (const w of config.warnings) console.log(`warning: ${w}`);
console.log(`settings file: ${config.file}`);
console.log(`key: ${config.apiKey ? `found (from ${config.keySource})` : "missing"}`);
console.log(`base URL: ${config.baseUrl}`);
console.log(`model: ${config.model}`);
if (!config.apiKey) process.exit(1);

try {
  const models = await listModels({ config });
  const deepseek = models.filter((m) => /deepseek/i.test(m));
  console.log(`models this key can use: ${models.length}; DeepSeek ones: ${deepseek.join(", ") || "(none)"}`);
  if (models.length && !models.includes(config.model)) {
    console.log(`warning: ${config.model} is not in that list`);
  }
} catch (e) {
  console.log(`GET /models failed: ${redact(e.message, config.apiKey)}`);
}

try {
  const t0 = Date.now();
  const result = await streamChat({
    config,
    messages: [{ role: "user", content: "Reply with the single word: ok" }],
    maxTokens: 1,
    idleMs: 30000,
  });
  console.log(
    `chat call: ${config.model} answered ${JSON.stringify(result.text)} in ${Date.now() - t0} ms` +
      ` (served by ${result.model}, finish ${result.finishReason}, ${result.usage?.total_tokens ?? "?"} tokens)`,
  );
} catch (e) {
  console.log(`chat call failed: ${redact(e.message, config.apiKey)}`);
  process.exit(1);
}
