// rillbuf: an OpenUI Lang renderer for Emacs.
//
// DeepSeek through its OpenAI-compatible API: settings and one streaming chat call.
//
// Settings come from the environment, else from a KEY=VALUE file read at the moment of each
// call: $RILLBUF_DEEPSEEK_ENV, by default ~/.config/rillbuf/deepseek.env (chmod 600).
//
//   DEEPSEEK_API_KEY   required
//   DEEPSEEK_MODEL     default deepseek-chat
//   DEEPSEEK_BASE_URL  default https://api.deepseek.com
//
// The key only ever goes into the Authorization header. It is never logged or sent to Emacs,
// and text that comes back from the API passes through `redact` before anyone sees it.
import fs from "node:fs";
import os from "node:os";
import path from "node:path";

export const DEFAULT_BASE_URL = "https://api.deepseek.com";
export const DEFAULT_MODEL = "deepseek-chat";

/** Where the settings file is: $RILLBUF_DEEPSEEK_ENV, else ~/.config/rillbuf/deepseek.env. */
export function envFilePath(env = process.env) {
  if (env.RILLBUF_DEEPSEEK_ENV) return env.RILLBUF_DEEPSEEK_ENV;
  const config = env.XDG_CONFIG_HOME || path.join(os.homedir(), ".config");
  return path.join(config, "rillbuf", "deepseek.env");
}

/** Parse KEY=VALUE lines: `#` comments, an optional `export`, optional quotes. */
export function parseEnvFile(text) {
  const out = {};
  for (const raw of text.split(/\r?\n/)) {
    const line = raw.trim();
    if (!line || line.startsWith("#")) continue;
    const m = /^(?:export\s+)?([A-Za-z_][A-Za-z0-9_]*)\s*=\s*(.*)$/.exec(line);
    if (!m) continue;
    let value = m[2].trim();
    const quoted = value.length >= 2 && (value[0] === '"' || value[0] === "'") && value.at(-1) === value[0];
    value = quoted ? value.slice(1, -1) : value.replace(/\s+#.*$/, "");
    out[m[1]] = value;
  }
  return out;
}

/**
 * The settings for the next call: {apiKey, model, baseUrl, file, keySource, warnings}.
 * apiKey is null when neither the environment nor the file has one. keySource says where
 * the key came from ("environment" or the file's path), never what it is.
 */
export function loadConfig(env = process.env) {
  const file = envFilePath(env);
  const warnings = [];
  let fromFile = {};
  try {
    const st = fs.statSync(file);
    if ((st.mode & 0o077) !== 0) warnings.push(`${file} can be read by other users: chmod 600 it`);
    fromFile = parseEnvFile(fs.readFileSync(file, "utf8"));
  } catch (e) {
    if (e?.code !== "ENOENT") warnings.push(`cannot read ${file} (${e?.code ?? "error"})`);
  }
  const pick = (name) => env[name] || fromFile[name] || null;
  return {
    apiKey: pick("DEEPSEEK_API_KEY"),
    keySource: env.DEEPSEEK_API_KEY ? "environment" : fromFile.DEEPSEEK_API_KEY ? file : null,
    model: pick("DEEPSEEK_MODEL") ?? DEFAULT_MODEL,
    baseUrl: (pick("DEEPSEEK_BASE_URL") ?? DEFAULT_BASE_URL).replace(/\/+$/, ""),
    file,
    warnings,
  };
}

/**
 * `text` with the key, key-shaped tokens and masked key tails ("****abcd", as APIs echo them
 * in authentication errors) taken out.
 */
export function redact(text, secret) {
  let s = String(text ?? "");
  if (secret && secret.length >= 4) s = s.split(secret).join("[redacted]");
  return s
    .replace(/\bsk-[A-Za-z0-9_-]{4,}/g, "sk-[redacted]")
    .replace(/\*{3,}[A-Za-z0-9_-]{1,12}/g, "****");
}

/** An Error whose message is safe to show and log. */
function safeError(message, config) {
  return new Error(redact(message, config.apiKey));
}

/** The error message in a failed API response body. */
function apiErrorMessage(body) {
  try {
    const j = JSON.parse(body);
    return j?.error?.message ?? j?.message ?? body;
  } catch {
    return body;
  }
}

/**
 * Ask for a chat completion and stream it. `onText` gets each piece of the answer's content
 * as it arrives; `onThinking` each piece of reasoning a reasoning model streams before it.
 * Resolves with {text, model, finishReason, usage}; rejects with an Error that is safe to
 * show, or with the abort reason when `signal` aborts.
 */
export async function streamChat({
  config,
  messages,
  signal,
  onText = () => {},
  onThinking = () => {},
  idleMs = 60000,
  maxTokens,
  fetchImpl = fetch,
}) {
  if (!config.apiKey) {
    throw new Error(`no DeepSeek key: put DEEPSEEK_API_KEY=... in ${config.file} (chmod 600)`);
  }
  // Give up when the API stays silent too long, as well as when the caller cancels.
  const idle = new AbortController();
  let timer;
  const arm = () => {
    clearTimeout(timer);
    timer = setTimeout(() => idle.abort(new Error(`DeepSeek sent nothing for ${idleMs / 1000} s`)), idleMs);
  };
  const both = signal ? AbortSignal.any([signal, idle.signal]) : idle.signal;
  arm();
  try {
    let res;
    try {
      res = await fetchImpl(`${config.baseUrl}/chat/completions`, {
        method: "POST",
        headers: {
          "content-type": "application/json",
          accept: "text/event-stream",
          authorization: `Bearer ${config.apiKey}`,
        },
        body: JSON.stringify({
          model: config.model,
          messages,
          stream: true,
          ...(maxTokens ? { max_tokens: maxTokens } : {}),
        }),
        signal: both,
      });
    } catch (e) {
      if (signal?.aborted) throw signal.reason;
      if (idle.signal.aborted) throw safeError(idle.signal.reason.message, config);
      throw safeError(`cannot reach ${config.baseUrl}: ${e?.cause?.code ?? e?.message ?? e}`, config);
    }
    if (!res.ok) {
      const body = await res.text().catch(() => "");
      throw safeError(`DeepSeek answered ${res.status}: ${apiErrorMessage(body).slice(0, 300)}`, config);
    }
    if (!res.body) throw safeError(`DeepSeek answered ${res.status} with an empty body`, config);

    let text = "";
    let model = config.model;
    let finishReason = null;
    let usage = null;
    let pending = "";
    const decoder = new TextDecoder();
    const handleLine = (line) => {
      if (!line.startsWith("data:")) return false; // comments (": keep-alive") and blank lines
      const data = line.slice(5).trim();
      if (data === "[DONE]") return true;
      let chunk;
      try {
        chunk = JSON.parse(data);
      } catch {
        return false;
      }
      if (chunk.model) model = chunk.model;
      if (chunk.usage) usage = chunk.usage;
      const choice = chunk.choices?.[0];
      if (choice?.finish_reason) finishReason = choice.finish_reason;
      // Providers name reasoning reasoning_content (DeepSeek) or reasoning; some send both.
      const thought = choice?.delta?.reasoning_content ?? choice?.delta?.reasoning;
      if (typeof thought === "string" && thought) onThinking(thought);
      const piece = choice?.delta?.content;
      if (typeof piece === "string" && piece) {
        text += piece;
        onText(piece);
      }
      return false;
    };
    try {
      outer: for await (const bytes of res.body) {
        arm();
        pending += decoder.decode(bytes, { stream: true });
        let nl;
        while ((nl = pending.indexOf("\n")) >= 0) {
          const line = pending.slice(0, nl).replace(/\r$/, "");
          pending = pending.slice(nl + 1);
          if (handleLine(line)) break outer;
        }
      }
      if (pending.trim()) handleLine(pending.trim());
    } catch (e) {
      if (signal?.aborted) throw signal.reason;
      if (idle.signal.aborted) throw safeError(idle.signal.reason.message, config);
      throw safeError(`the answer broke off: ${e?.message ?? e}`, config);
    }
    return { text, model, finishReason, usage };
  } finally {
    clearTimeout(timer);
  }
}

/** The model ids the key can use (GET /models). */
export async function listModels({ config, fetchImpl = fetch }) {
  if (!config.apiKey) throw new Error(`no DeepSeek key: put DEEPSEEK_API_KEY=... in ${config.file} (chmod 600)`);
  let res;
  try {
    res = await fetchImpl(`${config.baseUrl}/models`, {
      headers: { authorization: `Bearer ${config.apiKey}` },
      signal: AbortSignal.timeout(20000),
    });
  } catch (e) {
    throw safeError(`cannot reach ${config.baseUrl}: ${e?.cause?.code ?? e?.message ?? e}`, config);
  }
  const body = await res.text();
  if (!res.ok) throw safeError(`DeepSeek answered ${res.status}: ${apiErrorMessage(body).slice(0, 300)}`, config);
  return (JSON.parse(body).data ?? []).map((m) => m.id);
}
