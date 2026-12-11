# rillbuf: an OpenUI Lang renderer for Emacs.
EMACS ?= emacs
NODE  ?= node
# Reference checkout of github.com/thesysdev/openui (spec + conformance fixtures). Not vendored:
# make ref fetches it once (network), at the commit the results in README.md come from.
OPENUI_REF ?= /tmp/openui-ref
OPENUI_REF_COMMIT ?= 1d57534909714a1006ad5614444a6bfb3532dc1d
OPENUI_REPO = https://github.com/thesysdev/openui
FIXTURES = $(OPENUI_REF)/spec/fixtures/1.0/library.json
# The recorded answer make try replays.
STREAM ?= examples/streams/vps-plans.jsonl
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

.PHONY: install installed ref try spike compile clean test test-bridge test-elisp conformance library system-prompt

install: ## install the sidecar's pinned dependencies (npm ci in bridge/)
	cd bridge && $(NPM_ENV) npm ci --no-fund --no-audit

installed:
	@test -d bridge/node_modules/@openuidev/lang-core || { \
	  echo "rillbuf: the sidecar's dependencies are missing. Run: make install"; exit 1; }

ref: ## fetch the OpenUI spec fixtures once (pinned commit) into OPENUI_REF
	@if [ -f $(FIXTURES) ]; then \
	  have=$$(git -C $(OPENUI_REF) rev-parse HEAD 2>/dev/null); \
	  [ -z "$$have" ] || [ "$$have" = "$(OPENUI_REF_COMMIT)" ] || \
	    echo "note: $(OPENUI_REF) is at $$have, not $(OPENUI_REF_COMMIT); results may differ"; \
	elif [ -e $(OPENUI_REF) ]; then \
	  echo "rillbuf: $(OPENUI_REF) exists but holds no spec/fixtures/1.0."; \
	  echo "  Remove it and run make ref again, or point OPENUI_REF at a checkout of $(OPENUI_REPO)."; \
	  exit 1; \
	else \
	  echo "Fetching the OpenUI spec fixtures ($(OPENUI_REF_COMMIT)) into $(OPENUI_REF): once, needs network"; \
	  tmp=$(OPENUI_REF).part; rm -rf $$tmp; mkdir -p $$tmp && \
	  git -C $$tmp init -q && \
	  git -C $$tmp fetch -q --depth 1 $(OPENUI_REPO) $(OPENUI_REF_COMMIT) && \
	  git -C $$tmp -c advice.detachedHead=false checkout -q FETCH_HEAD && \
	  mv $$tmp $(OPENUI_REF) || { rm -rf $$tmp; \
	    echo "rillbuf: could not fetch the fixtures from $(OPENUI_REPO)."; \
	    echo "  They are needed once, with network access: run make ref again,"; \
	    echo "  or use a checkout you have: make conformance OPENUI_REF=/path/to/openui"; \
	    exit 1; }; \
	fi

try: installed ## offline demo: replay a recorded DeepSeek answer in emacs -nw (STREAM=...)
	$(EMACS) -nw -Q $(LISP_DIRS) -l rillbuf --eval '(rillbuf-replay-file "$(STREAM)")'

spike: ref ## M0 spike: stream the spec's worked example through the parser
	OPENUI_REF=$(OPENUI_REF) $(NODE) bridge/src/spike.mjs $(OPENUI_REF)/spec/fixtures/1.0/streaming/001-worked-example/chunks.json

compile: ## byte-compile the Elisp; any warning is an error
	$(BATCH) --eval '(setq byte-compile-error-on-warn t)' -f batch-byte-compile $(ELISP)

clean: ## remove compiled Elisp
	rm -f lisp/*.elc lisp/rillbuf-components/*.elc

test-elisp: installed ref ## ERT: snapshots, streaming, folding, forms, and the spec interactions from Emacs
	OPENUI_REF=$(OPENUI_REF) $(BATCH) -L test -l test/rillbuf-test.el -l test/rillbuf-interactions-test.el -f ert-run-tests-batch-and-exit

test-bridge: installed ## protocol v1, ask against a mock DeepSeek, rillbuf-view smoke test (real emacs in a pty)
	$(NODE) --test test/bridge.test.mjs test/assistant.test.mjs test/view.test.mjs

system-prompt: ## examples/system-prompt.txt from the LibrarySpec, narrowed to the components Emacs draws
	$(NODE) bridge/src/system-prompt.mjs --components "$(RENDERED)" $(addprefix --example ,$(PROMPT_EXAMPLES)) --out examples/system-prompt.txt

conformance: installed ref ## spec/fixtures/1.0 through the bridge, then the rendered coverage
	OPENUI_REF=$(OPENUI_REF) $(NODE) test/conformance.mjs
	@OPENUI_REF=$(OPENUI_REF) $(BATCH) -L test -l test/rillbuf-coverage.el 2>/dev/null

test: test-bridge test-elisp conformance ## everything

library: ## dev-only: regenerate bridge/library/rillbuf.json from @openuidev/react-ui
	cd tools/library-gen && $(NPM_ENV) npm ci --no-fund --no-audit && $(NODE) gen.mjs
