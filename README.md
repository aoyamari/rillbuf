# rillbuf

**rillbuf: an OpenUI Lang renderer for Emacs.**

rillbuf turns streamed [OpenUI Lang](https://www.openui.com/docs/openui-lang) answers into live
Emacs buffers: cards, tables, tabs, forms, charts, code and buttons drawn with text properties,
markers and button.el, updated in place while the answer arrives. It is an Emacs package
(`rillbuf-mode`, `M-x rillbuf-ask`, `M-x rillbuf-replay-file`), not a terminal UI.

![A recorded DeepSeek answer drawn by rillbuf in emacs -nw: a card, a table, tabs and a bar chart](docs/screenshot.png)

All 43 components of the library are drawn, forms are filled in the minibuffer, and the 12
interaction cases of the spec pass from Emacs itself. Answers stream live from DeepSeek
(`M-x rillbuf-ask`), follow-up buttons continue the conversation in the same buffer, and
recorded answers replay offline.

## Quickstart (offline, no API key)

Needs Emacs 29.1 or later (tested with 29.3), Node 20 or later (tested with 22), git and make.
The network is used twice, for `make install` (npm) and `make ref` (the spec's fixtures);
after that everything here runs offline.

```sh
cd rillbuf
make install                   # npm ci in bridge/ (lang-core 1.3.0, pinned)
make test                      # node tests, ERT, conformance
make ref && make conformance   # Parse: 59/59 ... Rendered: 43/43 components, 12/12 interactions
make try                       # replay a recorded answer in emacs -nw; C-x C-c quits
```

- `make try` runs `emacs -nw -Q -L lisp -l rillbuf --eval '(rillbuf-replay-file
  "examples/streams/vps-plans.jsonl")'`: a recorded DeepSeek answer, replayed with its real
  timing. `make try STREAM=examples/streams/vps-setup.jsonl` replays another one.
- `make ref` clones [thesysdev/openui](https://github.com/thesysdev/openui) at a pinned commit
  into `/tmp/openui-ref`, once. `make test` and `make conformance` run it themselves when the
  fixtures are missing, and say what to do if the clone fails. To use a checkout you already
  have: `make conformance OPENUI_REF=/path/to/openui`.
- Without `make install`, `make test`, `make conformance` and `make try` stop at once with
  "the sidecar's dependencies are missing. Run: make install".

## Install in your Emacs

Clone the repository, run `make install` in it once, then:

```elisp
(use-package rillbuf
  :load-path "~/src/rillbuf/lisp"   ; the clone's lisp/ directory
  :commands (rillbuf-ask rillbuf-replay-file rillbuf-render-file rillbuf-stream-file))
```

rillbuf finds its sidecar (`bridge/`) next to `lisp/`. For live answers, put
`DEEPSEEK_API_KEY` in `~/.config/rillbuf/deepseek.env` (see [docs/deepseek.md](docs/deepseek.md)).

## Use it

```sh
# Offline: a recorded DeepSeek answer, replayed with its timing
emacs -nw -Q -L lisp -l rillbuf --eval '(rillbuf-replay-file "examples/streams/tickets.jsonl")'
# Live: put DEEPSEEK_API_KEY in ~/.config/rillbuf/deepseek.env (see docs/deepseek.md), then
emacs -nw -Q -L lisp -l rillbuf -f rillbuf-ask
# From a pipe: whatever prints OpenUI Lang
cat examples/tickets-basic.oui | scripts/rillbuf-view
```

In the answer buffer:
- TAB folds the card or accordion section at point and S-TAB folds them all.
- `n`/`p` move between buttons and fields, and RET presses one. A button that asks the
  assistant (@ToAssistant) sends a follow-up, with the form's values, and the answer replaces
  this one.
- RET on a field edits it: an input reads a line in the minibuffer (with history), a select
  completes among its options, a text area opens a buffer where C-c C-c sets the text, and a
  check box, radio button or switch flips. A form button waits until every field keeps its
  rules, and shows what is wrong under each field.
- `]` and `[` show the next and previous tab.
- `v` shows the `$variables` and their values.
- `s` shows the raw OpenUI Lang (C-x b comes back).
- `e` lists the problems the runtime reported.
- `a` asks a follow-up of your own.
- `C-h m` shows every key.

While the model thinks, the header line counts its reasoning, then the answer draws itself as
it arrives.

## Commands

| command | what it does |
| --- | --- |
| `M-x rillbuf-ask` | ask DeepSeek; in an answer buffer it is a follow-up (C-u: a new conversation) |
| `M-x rillbuf-replay-file` | replay a recorded answer (`.jsonl`) or stream a program (`.oui`) |
| `M-x rillbuf-render-file` | show a program at once |
| `M-x rillbuf-stream-file` | draw what is written to a named pipe as it arrives |
| `scripts/rillbuf-view` | the same from a shell: `cmd \| rillbuf-view`, or a file |
| `scripts/record-answer` | ask once and save the stream for offline replay |
| `scripts/deepseek-check` | which models the key can use (never prints the key) |

`examples/streams/` holds five answers recorded from `deepseek-v4.1-flash`: `tickets`, `kyoto`,
`release`, `vps-plans` (a table, tabs with a chart and steps, and a form) and `vps-setup` (a
table, tabs with a bar chart and a bash code block, and a form with two selects).
`examples/system-prompt.txt` is the system prompt, generated from the LibrarySpec and limited
to the components rillbuf draws.

## Why this is Emacs, not a terminal renderer

rillbuf draws into an ordinary Emacs buffer and leaves the rest to Emacs:

- Cards and accordion sections fold with TAB, as Org headings do, through invisible text.
- Buttons are button.el buttons: `n`/`p`, RET and mouse-1 work, and `forward-button` finds them.
- Fields are read in the minibuffer: `read-string` with history, `completing-read` for a
  Select, `read-passwd` for a password, and a buffer of its own for a TextArea, finished with
  C-c C-c like a commit message or an Org source block.
- Code blocks are fontified by the language's own major mode (`python-mode`, `sh-mode`, ...),
  as Org fontifies source blocks, and "copy" puts the code on the kill ring.
- Faces inherit from standard ones (`bold`, `shadow`, `link`, `error`, font-lock faces), so
  the theme colors the answer, charts included.
- The raw OpenUI Lang is a buffer of its own: `s`, then C-x b back.
- `@OpenUrl` goes through `browse-url`, and `M-x customize-group rillbuf` sets the rest.
- Query and Mutation tools are Elisp functions (`rillbuf-define-tool`).
- `C-h m` lists every key; `scripts/rillbuf-view` puts all this behind a shell pipe.

## How it works

```
 recorded .jsonl ─┐
 DeepSeek (SSE) ──┼─▶ bridge/ (Node sidecar)  ── JSON lines ──▶ lisp/ (Emacs)
 pipe or .oui ────┘   @openuidev/lang-core       frame, stream,   rillbuf-mode buffer:
                      parser and runtime:        state, event,    keyed blocks at markers,
                      tree, $variables, forms,   tool_call        button.el, folds, faces
                      validation, actions     ◀──────────────────
                                                 action, input,   minibuffer, Elisp tools
                                                 tool_result
```

The sidecar runs the official runtime, so parsing, `$variables`, form state, validation and
actions come from `@openuidev/lang-core` itself, not from a reimplementation. Emacs draws each frame as keyed blocks
and redraws only the blocks that changed, so point, folds and the chosen tab stay where they
are while an answer streams. The protocol is in [docs/protocol.md](docs/protocol.md).

## Components

All 43 components of `bridge/library/rillbuf.json` (the react-ui openuiLibrary subset) have a
renderer and a golden snapshot in `test/snapshots/`.

| component | drawn as |
| --- | --- |
| Stack | children one under the other, or side by side for `"row"`, wrapping into a grid when they do not fit |
| Card, CardHeader | a box of Unicode lines that folds with TAB; title in bold, subtitle dimmed at the right |
| Separator | a rule, or a bar between children in a row |
| TextContent, MarkDownRenderer | filled text with Markdown faces and links; MarkDownRenderer also boxes fenced code |
| InlineHeader | a bold heading with its description |
| Callout, TextCallout | a colored bar with an icon, title and description |
| Tag, TagBlock | chips in inverse video, colored by variant; a Tag's Icon comes first |
| ListBlock, ListItem | numbered or bulleted items; an item with an action is a button |
| Button, Buttons | button.el buttons, inactive while the answer streams |
| Icon | one character for the lucide name, the name on hover |
| Table, Col | columns under bold labels, numbers right-aligned, wide cells wrapped |
| Tabs, TabItem | a bar of tab names (buttons, `]` and `[`) over the tab shown |
| Accordion, AccordionItem | sections that fold with TAB or RET on their title |
| Steps, StepsItem | numbered steps joined by a line |
| CodeBlock | a box fontified by the language's major mode, with a copy button |
| Form, FormControl, Label | labelled fields with hints, `*` for required ones, errors under them, then the buttons |
| Input, TextArea, Select, SelectItem | fields edited in the minibuffer, a buffer of their own, or with completion |
| CheckBoxGroup, CheckBoxItem, RadioGroup, RadioItem, SwitchGroup, SwitchItem | `[x]`, `(•)` and `[on ]` items that flip with RET |
| BarChart, HorizontalBarChart | block-character bars, to an eighth of a cell for one series, shaded per series |
| LineChart | points joined by dots on a grid, a mark per series |
| PieChart | one bar split in shares, then each slice with its percentage |
| Series | inside a chart; on its own, a sparkline |

## Conformance

`make conformance` runs [spec/fixtures/1.0](https://github.com/thesysdev/openui/tree/main/spec/fixtures/1.0)
through the rillbuf bridge (the same session code the sidecar runs for Emacs) and reads the
canonical result from the frames it sends:

```
Parse: 59/59
Bridge interactions: 12/12
Rendered: 43/43 components, 12/12 interactions
```

- **Parse:** every program case, streamed chunk by chunk and as one batch. It also checks that
  no frame shows an error before the stream ends.
- **Bridge interactions:** every `interactions.json`, replayed through the bridge's `action`,
  `input` and `tool_call` paths.
- **Rendered:** what the Emacs buffer actually shows. A component counts when it appears in a
  snapshot (`test/snapshots/*.oui`, drawn through the real sidecar) whose buffer text matches
  its golden `.txt`, drawn by its own renderer rather than as `[unsupported: X]`. An
  interaction case counts when its replay from an Emacs answer buffer gives the expected
  events, state and tool calls: the test pushes the rendered buttons, types into the
  minibuffer that a field asks with, and answers `tool_call` with Elisp tools
  (`test/rillbuf-interactions-test.el`).

## Demo video

**Watch it: [youtu.be/fs0nykq8ynY](https://youtu.be/fs0nykq8ynY)** (57 s, narrated, subtitled).

A one-minute narrated recording of a real `emacs -nw` session: streaming, folds, tabs, a
select read with `completing-read`, the source buffer, a pipe into `rillbuf-view`, and
`make conformance`. `scripts/record-demo.sh` makes it from scratch: it replays
`examples/streams/vps-setup.jsonl` (no API key), types the keys in tmux under asciinema, voices
the narration with a local text-to-speech model, draws the terminal with agg and burns the
subtitles in with ffmpeg. The video and everything else it makes go to `~/rillbuf-demo/`, not
into the repository. The only change to the recording: the silent wait while the Emacs tests
of `make conformance` run is shortened, and the video says so.

## Limitations

- The sidecar needs Node: the OpenUI runtime is JavaScript, and rillbuf uses it rather than a
  rewrite in Elisp.
- Live answers use DeepSeek's API only. Recorded answers, files and pipes need no model.
- A follow-up replaces the whole answer. Patching the current view in place
  (`mergeStatements`) is not done.
- Charts are text: block characters to an eighth of a cell, no SVG, even in a GUI frame.
- Fields are edited in the minibuffer or a buffer of their own, not typed into in place. They
  wait until the answer has finished streaming.
- An answer is laid out up to `rillbuf-max-width` (100 columns). Faces inherit standard ones,
  so any theme colors it, but most testing was in dark terminals at that width: light themes
  and 80x24 get less.
- Components outside the react-ui `openuiLibrary` subset (43 components) show as
  `[unsupported: Name]`.

## Layout

```
lisp/      the Emacs package: rillbuf-mode, renderer, components, input
bridge/    a small Node sidecar running the official @openuidev/lang-core runtime
           (library/rillbuf.json: the openuiLibrary subset rillbuf renders, 43 components)
docs/      protocol.md: the JSON-lines protocol between Emacs and the sidecar
           deepseek.md: the model's settings, the system prompt, recordings
examples/  system prompt, sample programs, recorded streams
test/      ert tests and the conformance adapter
scripts/   rillbuf-view, record-answer, record-demo.sh
demo/      the demo video: narration, the session's keys, the video build
tools/     dev-only: library-gen derives rillbuf.json from @openuidev/react-ui
```

## Make targets

```sh
make install       # npm ci in bridge/ (lang-core pinned to 1.3.0, telemetry off)
make try           # offline demo: replay STREAM (default examples/streams/vps-plans.jsonl)
make test          # protocol, ask (mock DeepSeek) and rillbuf-view tests, ERT, conformance
make compile       # byte-compile the Elisp, warnings are errors
make test-elisp    # ERT only; RILLBUF_UPDATE_SNAPSHOTS=1 rewrites the golden files
make ref           # fetch the spec's fixtures once, pinned commit, into OPENUI_REF (/tmp/openui-ref)
make conformance   # spec/fixtures/1.0 through the bridge and Emacs (runs make ref if needed)
make spike         # M0: streams spec Appendix A through the parser, prints the tree per chunk
make system-prompt # regenerate examples/system-prompt.txt from the renderers Emacs has
make library       # dev-only: regenerate bridge/library/rillbuf.json
```

## License

MIT. Conformance fixtures and the spec are from
[thesysdev/openui](https://github.com/thesysdev/openui) (MIT) and are fetched, not vendored.
