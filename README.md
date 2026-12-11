# openui-emacs

OpenUI for Emacs: a native Emacs renderer for [OpenUI Lang](https://www.openui.com/docs/openui-lang).
Streamed model answers become Emacs buffers with cards, tables, forms and charts, drawn with
text properties, overlays and widget.el, and updated in place while the answer arrives.

Status: work in progress (M0: scaffold and parser spike).

## Layout

```
lisp/      the Emacs package (major mode, renderer, components, input)
bridge/    a small Node sidecar running the official @openuidev/lang-core runtime
examples/  system prompt, sample programs, recorded streams
test/      ert tests and the conformance adapter
scripts/   demo and recording scripts
```

## Spike

```sh
make install   # npm ci in bridge/ (lang-core pinned to 1.3.0, telemetry off)
make spike     # streams spec Appendix A through the parser, prints the tree per chunk
```

## License

MIT. Conformance fixtures and the spec are from
[thesysdev/openui](https://github.com/thesysdev/openui) (MIT) and are fetched, not vendored.
