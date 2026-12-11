# rillbuf

**rillbuf: an OpenUI Lang renderer for Emacs.**

rillbuf turns streamed [OpenUI Lang](https://www.openui.com/docs/openui-lang) answers into live
Emacs buffers: cards, tables, forms and charts drawn with text properties, overlays and widget.el,
updated in place while the answer arrives. It is an Emacs package (`rillbuf-mode`, `M-x rillbuf-ask`,
`M-x rillbuf-replay-file`), not a terminal UI.

Status: work in progress (M0: scaffold and parser spike).

## Layout

```
lisp/      the Emacs package: rillbuf-mode, renderer, components, input
bridge/    a small Node sidecar running the official @openuidev/lang-core runtime
examples/  system prompt, sample programs, recorded streams
test/      ert tests and the conformance adapter
scripts/   rillbuf-view, demo and recording scripts
```

## Spike

```sh
make install   # npm ci in bridge/ (lang-core pinned to 1.3.0, telemetry off)
make spike     # streams spec Appendix A through the parser, prints the tree per chunk
```

## License

MIT. Conformance fixtures and the spec are from
[thesysdev/openui](https://github.com/thesysdev/openui) (MIT) and are fetched, not vendored.
