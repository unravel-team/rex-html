SHELL := /bin/bash
.SHELLFLAGS := -Eeu -o pipefail -c
.DEFAULT_GOAL := help

PREFIX ?= $(HOME)/.local
BINDIR ?= $(PREFIX)/bin
VERSION_SCRIPT := scripts/release.sh
# Keep compilation cache local even if the caller exports another path.
export ZIG_LOCAL_CACHE_DIR
override ZIG_LOCAL_CACHE_DIR := $(CURDIR)/.zig-cache

.PHONY: help
help: ## Show workflow targets
	@awk '/^[a-zA-Z0-9_-]+:.*##/ { printf "%-20s %s\n", substr($$1, 1, length($$1)-1), substr($$0, index($$0, "##") + 3) }' $(MAKEFILE_LIST)

.PHONY: doctor
doctor: ## Diagnose Zig, Git, Python and Rex; no host tools are installed
	@for tool in zig git python3 rex; do command -v $$tool >/dev/null && echo "$$tool: found" || echo "$$tool: missing"; done
	@zig version

.PHONY: init
init: ## Validate the dependency-free project; no installation or configuration needed
	@zig build check

.PHONY: check-format
check-format: ## Require zig fmt-clean source without rewriting it
	@zig fmt --check build.zig build.zig.zon src

.PHONY: check-lint
check-lint: ## Compile CLI and tests; Zig static diagnostics are errors, not warnings
	@zig build check

.PHONY: check
check: check-format check-lint ## Check formatting and compiler diagnostics without installing

.PHONY: format
format: ## Format Zig source and package metadata
	@zig fmt build.zig build.zig.zon src

.PHONY: test-unit
test-unit: ## Run Zig unit tests and executable CLI contracts
	@zig build test

.PHONY: test
test: test-unit ## Run default tests with Zig's built-in runner

.PHONY: test-rex
test-rex: ## Run the viewer in a pane of a private Rex server; needs rex on PATH
	@zig build
	@python3 tests/test-rex.py zig-out/bin/rex-html tests/fixtures

.PHONY: test-all
test-all: test test-rex ## Run all tests, with the private Rex server tests

.PHONY: build
build: check test ## Wait for gates, then build release-safe binary with commit-count version
	@version=$$($(VERSION_SCRIPT) build-version) || exit 2; \
	zig build -Doptimize=ReleaseSafe -Dversion="$$version"
	@mkdir -p bin
	@install -m 755 zig-out/bin/rex-html bin/rex-html

.PHONY: install
install: build ## Build with gates, then install rex-html to BINDIR (default ~/.local/bin)
	@install -d "$(BINDIR)"
	@install -m 755 bin/rex-html "$(BINDIR)/rex-html"

.PHONY: uninstall
uninstall: ## Remove only the installed rex-html executable without building
	@rm -f -- "$(BINDIR)/rex-html"

.PHONY: ci
ci: check test ## Run all checks and tests; no third-party dependencies to audit

.PHONY: dev
dev: ## Run the CLI in development mode; pass ARGS='--version' to select an option
	@zig build run -- $(ARGS)

.PHONY: clean
clean: ## Remove generated executable artifacts
	@rm -rf -- bin zig-out

.PHONY: clean-cache
clean-cache: ## Remove only project compilation cache; refuse symlinks and preserve global cache
	@test ! -L .zig-cache || { echo "Refusing symlink cache path: .zig-cache"; exit 2; }
	@rm -rf -- .zig-cache

.PHONY: version
version: ## Print commit-count version or explicit unknown fallback
	@$(VERSION_SCRIPT) version

.PHONY: major
major: ## Bump major in VERSION and reset minor without committing
	@$(VERSION_SCRIPT) major

.PHONY: minor
minor: ## Bump minor in VERSION without committing
	@$(VERSION_SCRIPT) minor

.PHONY: release
release: ## Build clean standalone repository, then create a local annotated release tag
	@root=$$(git rev-parse --show-toplevel 2>/dev/null) || { echo "Release requires standalone Git repository."; exit 2; }; \
	[ "$$root" = "$$(pwd -P)" ] || { echo "Release must run from standalone project root."; exit 2; }; \
	if [ -n "$$(git status --porcelain --untracked-files=all)" ]; then echo "Release requires clean committed state."; exit 2; fi; \
	$(VERSION_SCRIPT) build-version >/dev/null
	@$(MAKE) --no-print-directory build
	@if [ -n "$$(git status --porcelain --untracked-files=all)" ]; then echo "Build changed release state."; exit 2; fi
	@version=$$($(VERSION_SCRIPT) build-version) || exit 2; tag="v$$version"; \
	if git rev-parse --verify --quiet "refs/tags/$$tag" >/dev/null; then echo "$$tag already exists."; exit 2; fi; \
	git tag --annotate "$$tag" --message "Release $$tag"
