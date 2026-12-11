// rillbuf: an OpenUI Lang renderer for Emacs.
//
// The assistant behind `ask`. Each sidecar (one per Emacs answer buffer) holds one
// conversation: the generated system prompt, then the user's prompts and the programs that
// came back. An answer streams into the session as it arrives, and can be recorded as a
// replayable stream (.jsonl, see replay.mjs).
import fs from "node:fs";
import path from "node:path";
import { loadConfig, redact, streamChat } from "./deepseek.mjs";

/** Conversation turns kept for the next question (older ones are dropped). */
export const MAX_TURNS = 8;

/**
 * The user message for an ask: the prompt, plus the context of an @ToAssistant action and
 * the form state it carried, as labelled JSON.
 */
export function userMessage({ prompt, context, formState }) {
  const parts = [String(prompt ?? "")];
  const present = (v) => v != null && !(typeof v === "object" && Object.keys(v).length === 0);
  if (present(context)) parts.push(`Context: ${JSON.stringify(context)}`);
  if (present(formState)) parts.push(`Form state: ${JSON.stringify(formState)}`);
  return parts.join("\n\n");
}

/** A recorder of stream chunks with the time since the previous one, written as .jsonl. */
class Recorder {
  constructor(file, header) {
    this.file = file;
    this.header = header;
    this.lines = [];
    this.last = Date.now();
  }

  add(text) {
    this.push({ text });
  }

  /** Reasoning: only how much, never what. */
  think(chars) {
    this.push({ thinking: chars });
  }

  push(line) {
    const now = Date.now();
    this.lines.push({ delay: now - this.last, ...line });
    this.last = now;
  }

  write(extra) {
    fs.mkdirSync(path.dirname(this.file), { recursive: true });
    const out = [{ ...this.header, ...extra }, ...this.lines].map((o) => JSON.stringify(o)).join("\n");
    fs.writeFileSync(this.file, out + "\n");
  }
}

/**
 * An `ask` handler for Session. `systemPrompt` is a function returning the system prompt's
 * text (read when asked, so a regenerated prompt takes effect at once).
 */
export function createAssistant({ systemPrompt, log = () => {}, env = process.env, stream = streamChat }) {
  const history = [];

  return function ask(msg, session) {
    const config = loadConfig(env);
    for (const w of config.warnings) log(w);
    const content = userMessage(msg);
    // An answer replayed or loaded before the first question is the conversation so far, so
    // its buttons can follow up. A recorded stream knows its prompt.
    if (history.length === 0 && session.text && !session.streaming) {
      history.push(
        { role: "user", content: session.prompt ?? "(an earlier question)" },
        { role: "assistant", content: session.text },
      );
    }
    let messages = null;
    let setupError = null;
    try {
      messages = [{ role: "system", content: systemPrompt() }, ...history, { role: "user", content }];
    } catch (e) {
      setupError = e;
    }
    const ac = session.startProducer("ask", { model: config.model, prompt: String(msg.prompt ?? "") });
    const recorder = msg.record
      ? new Recorder(path.resolve(String(msg.record)), {
          rillbuf: "stream",
          prompt: content,
          model: config.model,
          recorded: new Date().toISOString(),
        })
      : null;
    let answer = "";

    const done = (extra = {}) => {
      // What was shown is what the model said, also when cancelled part way.
      if (answer) {
        history.push({ role: "user", content }, { role: "assistant", content: answer });
        while (history.length > MAX_TURNS * 2) history.splice(0, 2);
      }
      if (recorder) {
        try {
          recorder.write(extra);
          log(`recorded ${recorder.lines.length} chunks to ${recorder.file}`);
        } catch (e) {
          log(`cannot record to ${recorder.file}: ${e?.message ?? e}`);
        }
      }
    };

    if (setupError) {
      session.producer = null;
      const message = redact(setupError?.message ?? setupError, config.apiKey);
      log(`ask failed: ${message}`);
      session.send({ type: "stream", stream: session.streamId, status: "error", message });
      session.finish({ failed: true });
      return;
    }

    stream({
      config,
      messages,
      signal: ac.signal,
      onText: (piece) => {
        if (session.producer !== ac) return;
        answer += piece;
        recorder?.add(piece);
        session.append(piece);
      },
      onThinking: (piece) => {
        if (session.producer !== ac) return;
        recorder?.think(piece.length);
        session.think(piece.length);
      },
    })
      .then((result) => {
        if (session.producer !== ac) return;
        session.producer = null;
        done({ finishReason: result.finishReason, usage: result.usage, servedBy: result.model });
        session.finish({ model: result.model, finishReason: result.finishReason, usage: result.usage });
      })
      .catch((e) => {
        if (ac.signal.aborted) {
          // Cancelled: Session.cancel has finished the stream already.
          done({ cancelled: true });
          return;
        }
        if (session.producer !== ac) return;
        session.producer = null;
        const message = redact(e?.message ?? e, config.apiKey);
        log(`ask failed: ${message}`);
        session.send({ type: "stream", stream: session.streamId, status: "error", message });
        done({ error: message });
        session.finish({ failed: true });
      });
  };
}
