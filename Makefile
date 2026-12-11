# rillbuf: an OpenUI Lang renderer for Emacs.
EMACS ?= emacs
NODE  ?= node
# Reference checkout of github.com/thesysdev/openui (spec + conformance fixtures). Not vendored.
OPENUI_REF ?= /tmp/openui-ref
# lang-core sends install telemetry from postinstall unless disabled.
NPM_ENV = OPENUI_TELEMETRY_DISABLED=1 DO_NOT_TRACK=1
LISP_DIRS = -L lisp -L lisp/rillbuf-components
# Prefer a newer .el over a stale .elc left by make compile.
BATCH = $(EMACS) -Q --batch $(LISP_DIRS) --eval '(setq load-prefer-newer t)'
ELISP = lisp/rillbuf-render.el lisp/rillbuf-bridge.el lisp/rillbuf-source.el \
        $(wildcard lisp/rillbuf-components/*.el) lisp/rillbuf.el

# Components Emacs draws: the system prompt offers the model only these.
RENDERED = $(shell $(BATCH) -l rillbuf --eval '(princ (mapconcat (function identity) (sort (hash-table-keys rillbuf-components) (function string<)) ","))' 2>/dev/null)
PROMPT_EXAMPLES = examples/tickets-basic.oui examples/deploy-review.oui

.PHONY: install ref spike compile clean test test-bridge test-elisp conformance library system-prompt

install: ## install the sidecar's pinned dependencies (npm ci in bridge/)
	cd bridge && $(NPM_ENV) npm ci --no-fund --no-audit

ref: ## clone the OpenUI reference repo (spec + fixtures) if missing
	test -d $(OPENUI_REF) || git clone --depth 1 https://github.com/thesysdev/openui $(OPENUI_REF)

spike: ref ## M0 spike: stream the spec's worked example through the parser
	OPENUI_REF=$(OPENUI_REF) $(NODE) bridge/src/spike.mjs $(OPENUI_REF)/spec/fixtures/1.0/streaming/001-worked-example/chunks.json

compile: ## byte-compile the Elisp; any warning is an error
	$(BATCH) --eval '(setq byte-compile-error-on-warn t)' -f batch-byte-compile $(ELISP)

clean: ## remove compiled Elisp
	rm -f lisp/*.elc lisp/rillbuf-components/*.elc

test-elisp: ## ERT: snapshots of the rendered buffer, streaming, folding, actions
	$(BATCH) -L test -l test/rillbuf-test.el -l test/rillbuf-interactions-test.el -f ert-run-tests-batch-and-exit

test-bridge: ## protocol v1, ask against a mock DeepSeek, rillbuf-view smoke test (real emacs in a pty)
	$(NODE) --test test/bridge.test.mjs test/assistant.test.mjs test/view.test.mjs

system-prompt: ## examples/system-prompt.txt from the LibrarySpec, narrowed to the components Emacs draws
	$(NODE) bridge/src/system-prompt.mjs --components "$(RENDERED)" $(addprefix --example ,$(PROMPT_EXAMPLES)) --out examples/system-prompt.txt

conformance: ref ## spec/fixtures/1.0 through the bridge, then the rendered coverage
	OPENUI_REF=$(OPENUI_REF) $(NODE) test/conformance.mjs
	@$(BATCH) -L test -l test/rillbuf-coverage.el 2>/dev/null

test: test-bridge test-elisp conformance ## everything

library: ## dev-only: regenerate bridge/library/rillbuf.json from @openuidev/react-ui
	cd tools/library-gen && $(NPM_ENV) npm ci --no-fund --no-audit && $(NODE) gen.mjs
