# rillbuf

**rillbuf: an OpenUI Lang renderer for Emacs.**

rillbuf turns streamed [OpenUI Lang](https://www.openui.com/docs/openui-lang) answers into live
Emacs buffers: cards, tables, forms and charts drawn with text properties, overlays and widget.el,
updated in place while the answer arrives. It is an Emacs package (`rillbuf-mode`, `M-x rillbuf-ask`,
`M-x rillbuf-replay-file`), not a terminal UI.

Status: work in progress. M1 done: the bridge speaks [protocol v1](docs/protocol.md) and passes
the spec's conformance fixtures; the Emacs renderer arrives in M2.

## Conformance

`make conformance` runs [spec/fixtures/1.0](https://github.com/thesysdev/openui/tree/main/spec/fixtures/1.0)
through the rillbuf bridge (the same session code the sidecar runs for Emacs) and reads the
canonical result from the frames it sends:

```
Parse: 59/59
Bridge interactions: 12/12
Rendered: 0/43 components, 0/12 interactions   (Emacs snapshot tests start in M2)
```

- **Parse:** every program case, streamed chunk by chunk and as one batch. It also checks that
  no frame shows an error before the stream ends.
- **Bridge interactions:** every `interactions.json`, replayed through the bridge's `action`,
  `input` and `tool_call` paths.
- **Rendered:** what the Emacs buffer actually shows, from snapshot tests.

## Layout

```
lisp/      the Emacs package: rillbuf-mode, renderer, components, input
bridge/    a small Node sidecar running the official @openuidev/lang-core runtime
           (library/rillbuf.json: the openuiLibrary subset rillbuf renders, 43 components)
docs/      protocol.md: the JSON-lines protocol between Emacs and the sidecar
examples/  system prompt, sample programs, recorded streams
test/      ert tests and the conformance adapter
scripts/   rillbuf-view, demo and recording scripts
tools/     dev-only: library-gen derives rillbuf.json from @openuidev/react-ui
```

## Make targets

```sh
make install       # npm ci in bridge/ (lang-core pinned to 1.3.0, telemetry off)
make test          # protocol tests + conformance
make conformance   # spec/fixtures/1.0 through the bridge (clones the spec repo to /tmp/openui-ref)
make spike         # M0: streams spec Appendix A through the parser, prints the tree per chunk
make library       # dev-only: regenerate bridge/library/rillbuf.json
```

## License

MIT. Conformance fixtures and the spec are from
[thesysdev/openui](https://github.com/thesysdev/openui) (MIT) and are fetched, not vendored.
