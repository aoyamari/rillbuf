# rillbuf: an OpenUI Lang renderer for Emacs.
EMACS ?= emacs
NODE  ?= node
# Reference checkout of github.com/thesysdev/openui (spec + conformance fixtures). Not vendored.
OPENUI_REF ?= /tmp/openui-ref
# lang-core sends install telemetry from postinstall unless disabled.
NPM_ENV = OPENUI_TELEMETRY_DISABLED=1 DO_NOT_TRACK=1
COMPONENTS = $(shell $(NODE) -p 'Object.keys(require("./bridge/library/rillbuf.json").components).length')

.PHONY: install ref spike test test-bridge conformance library

install: ## install the sidecar's pinned dependencies (npm ci in bridge/)
	cd bridge && $(NPM_ENV) npm ci --no-fund --no-audit

ref: ## clone the OpenUI reference repo (spec + fixtures) if missing
	test -d $(OPENUI_REF) || git clone --depth 1 https://github.com/thesysdev/openui $(OPENUI_REF)

spike: ref ## M0 spike: stream the spec's worked example through the parser
	OPENUI_REF=$(OPENUI_REF) $(NODE) bridge/src/spike.mjs $(OPENUI_REF)/spec/fixtures/1.0/streaming/001-worked-example/chunks.json

test-bridge: ## protocol v1 tests: spawn the sidecar and talk JSON lines
	$(NODE) --test test/bridge.test.mjs

conformance: ref ## spec/fixtures/1.0 through the bridge, then the rendered coverage
	OPENUI_REF=$(OPENUI_REF) $(NODE) test/conformance.mjs
	@echo "Rendered: 0/$(COMPONENTS) components, 0/12 interactions (Emacs snapshot tests start in M2)"

test: test-bridge conformance ## everything

library: ## dev-only: regenerate bridge/library/rillbuf.json from @openuidev/react-ui
	cd tools/library-gen && $(NPM_ENV) npm ci --no-fund --no-audit && $(NODE) gen.mjs
