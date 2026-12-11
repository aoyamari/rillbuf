# rillbuf

**rillbuf: an OpenUI Lang renderer for Emacs.**

rillbuf turns streamed [OpenUI Lang](https://www.openui.com/docs/openui-lang) answers into live
Emacs buffers: cards, lists, buttons, tags and callouts drawn with text properties, markers and
button.el, updated in place while the answer arrives. It is an Emacs package (`rillbuf-mode`, `M-x rillbuf-ask`,
`M-x rillbuf-replay-file`), not a terminal UI.

Status: work in progress. M3 done: answers stream live from DeepSeek (`M-x rillbuf-ask`),
follow-up buttons continue the conversation in the same buffer, and recorded answers replay
offline. Forms, tabs and tables arrive in M4.

## Try it

```sh
make install
# Offline: a recorded DeepSeek answer, replayed with its timing
emacs -nw -Q -L lisp -l rillbuf --eval '(rillbuf-replay-file "examples/streams/tickets.jsonl")'
# Live: put DEEPSEEK_API_KEY in ~/.config/rillbuf/deepseek.env (see docs/deepseek.md), then
emacs -nw -Q -L lisp -l rillbuf -f rillbuf-ask
# From a pipe: whatever prints OpenUI Lang
cat examples/tickets-basic.oui | scripts/rillbuf-view
```

In the answer buffer:
- TAB folds the card at point and S-TAB folds them all.
- `n`/`p` move between buttons and RET presses one. A button that asks the assistant
  (@ToAssistant) sends a follow-up and the answer replaces this one.
- `a` asks a follow-up of your own.
- `s` shows the raw OpenUI Lang (C-x b comes back).
- `e` lists the problems the runtime reported.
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

`examples/streams/` holds three answers recorded from `deepseek-v4.1-flash`: `tickets`, `kyoto`
and `release`. `examples/system-prompt.txt` is the system prompt, generated from the
LibrarySpec and limited to the components rillbuf draws.

## Conformance

`make conformance` runs [spec/fixtures/1.0](https://github.com/thesysdev/openui/tree/main/spec/fixtures/1.0)
through the rillbuf bridge (the same session code the sidecar runs for Emacs) and reads the
canonical result from the frames it sends:

```
Parse: 59/59
Bridge interactions: 12/12
Rendered: 14/43 components, 0/12 interactions
```

- **Parse:** every program case, streamed chunk by chunk and as one batch. It also checks that
  no frame shows an error before the stream ends.
- **Bridge interactions:** every `interactions.json`, replayed through the bridge's `action`,
  `input` and `tool_call` paths.
- **Rendered:** what the Emacs buffer actually shows. A component counts when it appears in a
  snapshot (`test/snapshots/*.oui`, drawn through the real sidecar) whose buffer text matches
  its golden `.txt`, drawn by its own renderer rather than as `[unsupported: X]`. Interactions
  count once Emacs replays them itself (M4).

## Layout

```
lisp/      the Emacs package: rillbuf-mode, renderer, components, input
bridge/    a small Node sidecar running the official @openuidev/lang-core runtime
           (library/rillbuf.json: the openuiLibrary subset rillbuf renders, 43 components)
docs/      protocol.md: the JSON-lines protocol between Emacs and the sidecar
           deepseek.md: the model's settings, the system prompt, recordings
examples/  system prompt, sample programs, recorded streams
test/      ert tests and the conformance adapter
scripts/   rillbuf-view, demo and recording scripts
tools/     dev-only: library-gen derives rillbuf.json from @openuidev/react-ui
```

## Make targets

```sh
make install       # npm ci in bridge/ (lang-core pinned to 1.3.0, telemetry off)
make test          # protocol + ask (mock DeepSeek) tests, ERT (snapshots, streaming) + conformance
make compile       # byte-compile the Elisp, warnings are errors
make test-elisp    # ERT only; RILLBUF_UPDATE_SNAPSHOTS=1 rewrites the golden files
make conformance   # spec/fixtures/1.0 through the bridge (clones the spec repo to /tmp/openui-ref)
make spike         # M0: streams spec Appendix A through the parser, prints the tree per chunk
make system-prompt # regenerate examples/system-prompt.txt from the renderers Emacs has
make library       # dev-only: regenerate bridge/library/rillbuf.json
```

## License

MIT. Conformance fixtures and the spec are from
[thesysdev/openui](https://github.com/thesysdev/openui) (MIT) and are fetched, not vendored.
