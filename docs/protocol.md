# rillbuf bridge protocol, version 1

rillbuf: an OpenUI Lang renderer for Emacs.

Emacs starts one sidecar per rillbuf buffer:

```sh
node bridge/src/index.mjs [--library bridge/library/rillbuf.json] [--coalesce-ms 40] [--functions MOD.mjs]
                          [--system-prompt examples/system-prompt.txt]
```

The sidecar runs the official OpenUI runtime (`createRendererRuntime` from
`@openuidev/lang-core/runtime`). It parses and evaluates the answer, and holds state, queries,
mutations and actions. Emacs draws the trees the sidecar sends, and runs the tools that queries
and mutations call.

- Encoding: UTF-8 JSON, one object per line, ending in `\n`. Every object has a `type`.
- The sidecar's stdout carries protocol lines only. Logs go to stderr.
- When stdin closes, the sidecar lets a running replay or model answer finish, then exits.

## Sidecar → Emacs

| type | when |
| --- | --- |
| `ready` | once, first: protocol version, lang-core version, library name, root and components |
| `frame` | the evaluated tree. While streaming, at most one every `--coalesce-ms` (40 ms by default), then one final frame with `streaming: false`. Also sent after a state, query or tool change. A frame equal to the previous one is not sent. |
| `stream` | `status`: `start` (with `source`: `chunk`, `load`, `replay` or `ask`; an ask adds `model` and `prompt`), `end` (with `program`, the whole answer as received; `cancelled: true` after a cancel, `failed: true` after an error; an ask adds `model`, `finishReason` and `usage`), or `error` (with `message`, safe to show: it never holds the API key) |
| `text` | the answer's new text since the last `text` (for a live source view). It comes before the frame it belongs to. |
| `thinking` | a reasoning model is thinking before it answers: `chars`, the reasoning received so far. Never its text. At most one every 200 ms. |
| `event` | a host event from an action: `open_url`, `continue_conversation`, or a custom action's name |
| `tool_call` | a query or mutation calls a tool that Emacs implements. Answer with `tool_result`. |
| `state` | the answer to `state`: `state` maps each `$variable` to its value (null before an answer). |

```json
{"type":"ready","protocol":1,"langCore":"1.3.0","library":"rillbuf","root":"Stack","components":["Stack","Card","CardHeader","Button"]}
{"type":"stream","stream":3,"status":"start","source":"replay"}
{"type":"thinking","stream":3,"chars":412}
{"type":"text","stream":3,"text":"root = Stack([search, go])\nsearch = Inp"}
{"type":"frame","seq":12,"stream":3,"streaming":true,"root":{"$component":"Stack","key":"root","id":"root","partial":true,"props":{"children":[{"$component":"Input","key":"root/search","id":"search","partial":false,"props":{"name":"search","placeholder":"Search","value":{"$binding":"$q","value":"hi"}},"field":{"name":"search","form":null,"binding":"$q","value":"hi"}},{"$component":"Button","key":"root/go","id":"go","partial":false,"props":{"label":"Docs","action":{"$action":[{"action":"OpenUrl","args":["https://www.openui.com"]}]}}}]}},"meta":{"incomplete":true,"unresolved":["closed"],"orphans":[]},"queryLoading":false,"errors":[]}
{"type":"stream","stream":3,"status":"end","program":"root = Stack([search, go])\n..."}
{"type":"event","event":{"type":"continue_conversation","humanFriendlyMessage":"Send","params":{},"formName":"contact","formState":{"contact":{"email":{"value":"a@b.co","componentType":"input"}}}}}
{"type":"tool_call","id":7,"tool":"list_tickets","args":{}}
```

### Frames

- `seq` grows by one with every frame. `stream` counts answers. A new answer gets a new runtime, as react-lang keys one runtime per message.
- `errors` is always `[]` while `streaming` is true. The final frame carries the errors of language.md section 8.3: `{source, code, statementId?, component?, path?, toolName?, severity?, message, hint?}`.
- `meta` is the parse metadata: `incomplete`, `unresolved` (names not defined yet) and `orphans`.
- `queryLoading` is true while a query waits for its tool.

### Values in a tree

| value | wire form |
| --- | --- |
| component | `{"$component": "Card", "key", "id", "partial", "props", "field"?}` |
| action | `{"$action": [{"action": "OpenUrl", "args": ["https://..."]}]}`. This is the summary used by the conformance fixtures: `ToAssistant` (message, plus the context if any), `OpenUrl`, `Set` (target, evaluated value), `Reset` (targets), `Run` (statement id), and custom actions by name with their args in `params` order. It is data for display only: Emacs runs an action by sending `action` back. |
| binding | `{"$binding": "$q", "value": <current value>}` |
| anything else | plain JSON. A prop that is null or absent is left out. Array elements are kept, nulls included. |

- `key` identifies a node for the whole answer. It is the path of component ids from the root, joined by `/`. When an id repeats under one parent (a statement referenced twice, or `@Each`), the repeats get `#2`, `#3`, and so on. Emacs keys its regions and widgets by it.
- `id` is the component id: the statement name, or `name.n` for the nth inline call in statement `name`.
- `partial` is true while the node's statement is still arriving.
- `field` is present on field components: a `name` prop plus a bindable value prop (Input, TextArea, Select, CheckBoxGroup, RadioGroup, SwitchGroup). It holds `{name, form, binding, value, error?}`, where `value` is read from the state store, so Emacs never computes state itself. `error` is lang-core's message for a value that breaks the field's `rules` (`validate`), present only then; Emacs shows it once the reader has set the field or tried to send its form, and a form button does not run while a field of its form has one.
- An unknown component stays in the tree as a node. Emacs shows a diagnostic for it.

## Emacs → sidecar

```json
{"type":"tools","names":["list_tickets","list_buffers"]}
{"type":"chunk","text":"root = Stack([hea"}
{"type":"end"}
{"type":"load","text":"root = Stack([...])\n","streaming":false}
{"type":"replay","path":"examples/streams/tickets.jsonl","speed":1.0}
{"type":"ask","prompt":"Show me a support ticket dashboard","record":"/tmp/tickets.jsonl"}
{"type":"ask","prompt":"Draft replies","context":{"ids":[1,2]},"formState":{}}
{"type":"cancel"}
{"type":"state"}
{"type":"action","key":"root/actions/docs","prop":"action"}
{"type":"input","key":"root/search","value":"late"}
{"type":"tool_result","id":7,"result":{"rows":[{"title":"Login bug","status":"open"}]}}
```

| command | effect |
| --- | --- |
| `tools` | the tool names Emacs implements. Queries and mutations call them through `tool_call`. A name not listed fails with `tool-not-found`. |
| `chunk` | appends text to the answer. The first chunk after an end starts a new answer. |
| `end` | the host ends the stream (language.md section 4, rule 7). |
| `load` | replaces the answer with `text`, finished unless `streaming` is true. |
| `replay` | streams a file. For `*.jsonl`, each line is `{"delay": ms, "text": "chunk"}`, or `{"delay": ms, "thinking": chars}` while the model reasoned, after a header line `{"rillbuf": "stream", "prompt", "model", "recorded", ...}`. A header's `prompt` becomes the conversation's first question if `ask` follows. Any other file is cut into `chunkChars` characters (default 24) every `delayMs` ms (default 30). Timing is divided by `speed`. |
| `ask` | asks the model `prompt` and streams its answer. The sidecar keeps the conversation: the system prompt, then each question and the program that came back (the last 8 turns). A replayed or loaded answer before the first ask counts as the first turn. `context` and `formState` (from an @ToAssistant action) go with the question as labelled JSON. With `record`, the answer is also written to that path as a replayable `.jsonl`. The model's settings are in [deepseek.md](deepseek.md). |
| `cancel` | stops the running answer and keeps what arrived. |
| `state` | asks for the state store (`M-x rillbuf-show-state`, and the interaction tests). |
| `action` | runs the action prop `prop` (default `action`) of node `key`, as react-lang's Button does: `triggerAction(label, formName, action)`. Ignored while streaming. |
| `input` | sets the field of node `key`: its bound `$variable`, or its form field, with `componentType` set to the lower-case component name. Ignored while streaming. |
| `tool_result` | answers `tool_call` `id` with `result`, or with `error` (a message) to fail it. |
