# openui-emacs: OpenUI Lang rendered natively in Emacs.
EMACS ?= emacs
NODE  ?= node
# Reference checkout of github.com/thesysdev/openui (fixtures, spec). Not vendored.
OPENUI_REF ?= /tmp/openui-ref
# lang-core sends install telemetry from postinstall unless disabled.
NPM_ENV = OPENUI_TELEMETRY_DISABLED=1 DO_NOT_TRACK=1

.PHONY: install spike ref

install: ## install the Node sidecar's pinned dependencies
	cd bridge && $(NPM_ENV) npm ci --no-fund --no-audit

ref: ## clone the OpenUI reference repo (spec + fixtures) if missing
	test -d $(OPENUI_REF) || git clone --depth 1 https://github.com/thesysdev/openui $(OPENUI_REF)

spike: ref ## M0 spike: stream the spec's worked example through the parser
	OPENUI_REF=$(OPENUI_REF) $(NODE) bridge/src/spike.mjs $(OPENUI_REF)/spec/fixtures/1.0/streaming/001-worked-example/chunks.json
