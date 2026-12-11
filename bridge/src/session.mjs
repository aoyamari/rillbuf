// rillbuf: an OpenUI Lang renderer for Emacs.
//
// One Session per Emacs buffer: it owns the text of the current answer, the official renderer
// runtime (@openuidev/lang-core/runtime) that parses and evaluates it, and the frames sent to
// Emacs. It follows the runtime's reference port (runtime/renderer/__tests__/headless.ts):
// render, then mount (first time) or commit, then render again; a store or query change
// renders again.
//
// Commands and messages are protocol v1 (docs/protocol.md). `send` receives each outgoing
// message as an object; the caller writes it as one JSON line.
import { resolveStateField } from "@openuidev/lang-core";
import { createRendererRuntime } from "@openuidev/lang-core/runtime";
import { replay } from "./replay.mjs";
import { toWire } from "./wire.mjs";

export const PROTOCOL = 1;

/** The structural fields of an error (language.md, section 8.3) plus its text for the reader. */
function slimError(e) {
  const keys = ["source", "code", "statementId", "component", "path", "toolName", "severity", "message", "hint"];
  return Object.fromEntries(keys.filter((k) => e[k] != null && e[k] !== "").map((k) => [k, e[k]]));
}

export class Session {
  /**
   * @param {object} options
   * @param {{library: object, fields: Map, actionParams: object}} options.lib  from loadLibrary
   * @param {(msg: object) => void} options.send  receives every outgoing message
   * @param {number} [options.coalesceMs]  at most one frame per this many ms while streaming
   * @param {number} [options.toolTimeoutMs]  a tool call Emacs does not answer fails after this
   * @param {(line: string) => void} [options.log]  diagnostics (stderr in the sidecar)
   * @param {(prompt: object, session: Session) => void} [options.ask]  starts a model answer
   */
  constructor({ lib, send, coalesceMs = 40, toolTimeoutMs = 30000, log = () => {}, ask }) {
    this.lib = lib;
    this.send = send;
    this.coalesceMs = coalesceMs;
    this.toolTimeoutMs = toolTimeoutMs;
    this.log = log;
    this.askHandler = ask;

    this.text = "";
    this.streaming = false;
    this.source = null;
    this.streamId = 0;
    this.seq = 0;

    this.runtime = null;
    this.unsubscribe = null;
    this.mounted = false;
    this.out = null;
    this.index = new Map();
    this.errors = [];
    this.lastBody = null;
    this.sentText = 0;
    this.lastEmitAt = 0;
    this.timer = null;
    this.rerenderQueued = false;
    this.producer = null;

    this.toolProvider = undefined;
    this.pendingTools = new Map();
    this.toolSeq = 0;
  }

  // ─── Commands ───

  /** Dispatch one command from Emacs. Never throws: failures are logged. */
  async handle(msg) {
    try {
      switch (msg?.type) {
        case "tools":
          return this.setTools(msg.names ?? []);
        case "chunk":
          return this.chunk(String(msg.text ?? ""));
        case "end":
          return this.end();
        case "load":
          return this.load(String(msg.text ?? ""), !!msg.streaming);
        case "replay":
          return this.replay(msg.path, msg);
        case "ask":
          return this.ask(msg);
        case "cancel":
          return this.cancel();
        case "state":
          return this.sendState();
        case "action":
          return await this.action(msg.key, msg.prop ?? "action");
        case "input":
          return this.input(msg.key, msg.value);
        case "tool_result":
          return this.toolResult(msg.id, msg.result, msg.error);
        default:
          this.log(`unknown command: ${JSON.stringify(msg?.type)}`);
      }
    } catch (e) {
      this.log(`command ${msg?.type} failed: ${e?.stack ?? e}`);
    }
  }

  /** Append Emacs's own text to the answer; the first chunk after an end starts a new stream. */
  chunk(text) {
    if (!this.streaming || this.source !== "chunk") this.startStream("chunk");
    this.append(text);
  }

  /** The host ends the stream (language.md, section 4, rule 7). */
  end() {
    if (!this.streaming) return;
    this.stopProducer();
    this.finish();
  }

  /** Replace the answer with `text`: a finished answer, or the start of a streamed one. */
  load(text, streaming = false) {
    this.startStream("load");
    this.text = text;
    if (streaming) this.schedule();
    else this.finish();
  }

  /** Stream a recorded answer from `path` (see replay.mjs). */
  replay(path, { speed = 1, chunkChars, delayMs } = {}) {
    const ac = this.startProducer("replay");
    replay(path, {
      speed,
      chunkChars,
      delayMs,
      signal: ac.signal,
      onChunk: (t) => this.append(t),
      onThinking: (n) => this.think(n),
      onHeader: (h) => {
        if (typeof h.prompt === "string") this.prompt = h.prompt;
      },
    })
      .then(() => {
        if (this.producer !== ac) return;
        this.producer = null;
        this.finish();
      })
      .catch((e) => {
        if (this.producer !== ac) return;
        this.producer = null;
        this.send({ type: "stream", stream: this.streamId, status: "error", message: String(e?.message ?? e) });
        this.finish();
      });
  }

  /** Start a model answer; the handler streams through `startProducer`/`append`/`finish`. */
  ask(msg) {
    if (!this.askHandler) {
      this.send({ type: "stream", stream: this.streamId, status: "error", message: "ask is not available in this sidecar" });
      return;
    }
    this.askHandler(msg, this);
  }

  /** Stop the running answer and keep what arrived; the end message says `cancelled`. */
  cancel() {
    if (!this.streaming) return;
    this.stopProducer();
    this.clearThinking();
    this.finish({ cancelled: true });
  }

  /** Run the action prop `prop` of node `key` (a Button click), as react-lang's Button does. */
  async action(key, prop) {
    if (this.streaming) return this.log(`action ignored while streaming: ${key}`);
    const hit = this.index.get(key);
    if (!hit || !this.out) return this.log(`action: no node ${key}`);
    const { node, formName } = hit;
    const p = node.props;
    const label = typeof p.label === "string" ? p.label : typeof p.title === "string" ? p.title : "";
    await this.out.view.triggerAction(label, formName, p[prop] ?? undefined);
  }

  /** Set the value of field node `key`: its bound `$variable`, or its form field. */
  input(key, value) {
    if (this.streaming) return this.log(`input ignored while streaming: ${key}`);
    const hit = this.index.get(key);
    if (!hit || !this.out) return this.log(`input: no node ${key}`);
    const { node, formName } = hit;
    const view = this.out.view;
    const spec = this.lib.fields.get(node.typeName);
    const name = node.props.name;
    const bound = spec?.valueProp ? node.props[spec.valueProp] : undefined;
    // componentType is up to each platform (fixtures README); rillbuf uses the type name.
    const componentType = node.typeName.toLowerCase();
    const field = resolveStateField(
      name,
      bound,
      view.store,
      view.evaluationContext,
      (n) => view.getFieldValue(formName, n),
      (n, v) => view.setFieldValue(formName, componentType, n, v),
    );
    if (field.isReactive) field.setValue(value);
    else view.setFieldValue(formName, componentType, name, value);
  }

  /** Send the state store: every $variable's value (for inspection and tests). */
  sendState() {
    const state = this.out?.view.store.getSnapshot() ?? null;
    this.send({ type: "state", stream: this.streamId, state: state && JSON.parse(JSON.stringify(state)) });
  }

  /** The tools Emacs implements; queries and mutations call them through `tool_call`. */
  setTools(names) {
    this.toolProvider = names.length
      ? Object.fromEntries(names.map((n) => [n, (args) => this.callTool(n, args)]))
      : undefined;
    if (this.runtime && !this.streaming) this.onRuntimeChange();
  }

  toolResult(id, result, error) {
    const pending = this.pendingTools.get(id);
    if (!pending) return this.log(`tool_result for unknown call ${id}`);
    this.pendingTools.delete(id);
    if (error != null) pending.reject(new Error(String(error)));
    else pending.resolve(result ?? null);
  }

  /** Release the runtime, timers and pending tool calls. */
  close() {
    this.stopProducer();
    this.clearTimer();
    this.clearThinking();
    this.unsubscribe?.();
    this.runtime?.unmount();
    this.runtime = null;
    for (const [, p] of this.pendingTools) p.reject(new Error("session closed"));
    this.pendingTools.clear();
  }

  // ─── Streams ───

  /** A new answer: a new runtime, as react-lang keys one runtime per message. */
  startStream(source, extra = {}) {
    this.stopProducer();
    this.prompt = typeof extra.prompt === "string" ? extra.prompt : null;
    this.clearTimer();
    this.unsubscribe?.();
    this.runtime?.unmount();
    this.streamId += 1;
    this.source = source;
    this.text = "";
    this.streaming = true;
    this.mounted = false;
    this.out = null;
    this.index = new Map();
    this.errors = [];
    this.lastBody = null;
    this.sentText = 0;
    this.thinkingChars = 0;
    this.clearThinking();
    this.runtime = createRendererRuntime({
      library: this.lib.library,
      toolProvider: () => this.toolProvider,
      callbacks: () => ({
        onAction: (event) => this.send({ type: "event", event: JSON.parse(JSON.stringify(event)) }),
        onError: (errors) => {
          this.errors = errors;
        },
      }),
    });
    this.unsubscribe = this.runtime.subscribe(() => this.onRuntimeChange());
    this.send({ type: "stream", stream: this.streamId, status: "start", source, ...extra });
  }

  /** A producer (replay, model) streams into this session until it is stopped. */
  startProducer(source, extra) {
    this.startStream(source, extra);
    const ac = new AbortController();
    this.producer = ac;
    return ac;
  }

  append(text) {
    this.text += text;
    this.schedule();
  }

  /** The model reasons before answering: report how much, at most every 200 ms. */
  think(chars) {
    if (!this.streaming) return;
    this.thinkingChars += chars;
    if (this.thinkingTimer) return;
    const stream = this.streamId;
    let sent = this.thinkingChars;
    this.send({ type: "thinking", stream, chars: sent });
    const tick = () => {
      this.thinkingTimer = null;
      if (!this.streaming || this.streamId !== stream || this.thinkingChars === sent) return;
      sent = this.thinkingChars;
      this.send({ type: "thinking", stream, chars: sent });
      this.thinkingTimer = setTimeout(tick, 200);
    };
    this.thinkingTimer = setTimeout(tick, 200);
  }

  /** End the stream: one final frame with `streaming: false`, then the end message. */
  finish(extra = {}) {
    if (!this.streaming) return;
    this.clearTimer();
    this.streaming = false;
    this.emitFrame(true);
    this.send({ type: "stream", stream: this.streamId, status: "end", program: this.text, ...extra });
  }

  stopProducer() {
    const ac = this.producer;
    this.producer = null;
    ac?.abort();
  }

  clearTimer() {
    if (this.timer) clearTimeout(this.timer);
    this.timer = null;
  }

  clearThinking() {
    if (this.thinkingTimer) clearTimeout(this.thinkingTimer);
    this.thinkingTimer = null;
  }

  // ─── Frames ───

  /** Coalesce: at most one frame every `coalesceMs` while text arrives. */
  schedule() {
    if (this.timer) return;
    const wait = Math.max(0, this.lastEmitAt + this.coalesceMs - Date.now());
    this.timer = setTimeout(() => {
      this.timer = null;
      this.emitFrame();
    }, wait);
  }

  /** The runtime's store or queries changed: render again (coalesced while streaming). */
  onRuntimeChange() {
    if (this.rerenderQueued) return;
    this.rerenderQueued = true;
    queueMicrotask(() => {
      this.rerenderQueued = false;
      if (this.streaming) this.schedule();
      else this.emitFrame();
    });
  }

  renderCycle() {
    const rt = this.runtime;
    rt.render(this.text, this.streaming);
    if (!this.mounted) {
      this.mounted = true;
      rt.mount();
    } else {
      rt.commit();
    }
    return rt.render(this.text, this.streaming);
  }

  /** Render and send a frame, unless it equals the last one (`force` sends it anyway). */
  emitFrame(force = false) {
    if (!this.runtime) return;
    let out;
    try {
      out = this.renderCycle();
    } catch (e) {
      this.log(`render failed: ${e?.stack ?? e}`);
      return;
    }
    const { root, index } = toWire(out.tree.root, {
      view: out.view,
      fields: this.lib.fields,
      actionParams: this.lib.actionParams,
    });
    this.out = out;
    this.index = index;
    const meta = this.runtime.getParseResult()?.meta;
    const body = {
      streaming: this.streaming,
      root,
      meta: {
        incomplete: !!meta?.incomplete,
        unresolved: meta?.unresolved ?? [],
        orphans: meta?.orphaned ?? [],
      },
      queryLoading: !!out.tree.isQueryLoading,
      // Errors wait for the end of the stream, as in react-lang: no error flashes mid-stream.
      errors: this.streaming ? [] : this.errors.map(slimError),
    };
    // The answer's new text, for Emacs's live source buffer; sent even when the tree is the same.
    if (this.text.length > this.sentText) {
      this.send({ type: "text", stream: this.streamId, text: this.text.slice(this.sentText) });
      this.sentText = this.text.length;
    }
    const json = JSON.stringify(body);
    if (!force && json === this.lastBody) return;
    this.lastBody = json;
    this.lastEmitAt = Date.now();
    this.send({ type: "frame", seq: ++this.seq, stream: this.streamId, ...body });
  }

  // ─── Tools ───

  callTool(tool, args) {
    const id = ++this.toolSeq;
    this.send({ type: "tool_call", id, tool, args: args ?? {} });
    return new Promise((resolve, reject) => {
      const timer = setTimeout(() => {
        this.pendingTools.delete(id);
        reject(new Error(`tool ${tool} got no result within ${this.toolTimeoutMs} ms`));
      }, this.toolTimeoutMs);
      this.pendingTools.set(id, {
        resolve: (v) => (clearTimeout(timer), resolve(v)),
        reject: (e) => (clearTimeout(timer), reject(e)),
      });
    });
  }
}
