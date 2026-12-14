# 47monad GoMake v0.1.0
#
# =============================================================================
# ⚙️ Makefile Configuration
# =============================================================================
# Bind the template's own path when it is read. Using := (not =) means a wrapper
# that includes Gomake and then includes other files cannot redirect self-update
# or self-checksum to a later file.
SELF_FILE := $(lastword $(MAKEFILE_LIST))

# Self-update source.
#
# GOMAKE_REF must be an immutable revision (a tag or a full commit SHA), never a
# moving branch. GOMAKE_SHA256 is the expected SHA-256 of Makefile at that
# revision; `self-update` verifies it after downloading and before replacing the
# local file, so a moved ref or a tampered download cannot inject code.
#
# The digest covers the file *excluding the GOMAKE_SHA256 assignment itself*, so
# a release can pin its own checksum (a file cannot contain the hash of itself).
# Because that line is excluded from the hash, `self-update` also validates it as
# literal data: exactly one `GOMAKE_SHA256 ?= <64-hex>` assignment whose value
# equals the download's own filtered digest. Expressions, duplicates, an empty
# value, or a forged pin are rejected before anything is replaced.
#
# GOMAKE_ALLOW_UNVERIFIED=1 only waives the caller-side pin; it never skips the
# structural validation above.
GOMAKE_VERSION ?= v0.1.0
GOMAKE_REPO ?= 47monad/gomake
GOMAKE_REF ?= $(GOMAKE_VERSION)
GOMAKE_SHA256 ?= 5670ffa5d62a7c181965ab58b3442ab171907904ea2ae39e9718dbda32602a00
GOMAKE_ALLOW_UNVERIFIED ?= 0
# Exported so the recipe reads them as data, never interpolated into shell code.
export GOMAKE_REPO GOMAKE_REF GOMAKE_SHA256 GOMAKE_ALLOW_UNVERIFIED SELF_FILE

# SHA-256 command: sha256sum on GNU/Linux, shasum on macOS.
SHA256 ?= $(shell command -v sha256sum >/dev/null 2>&1 && echo sha256sum || echo "shasum -a 256")
SHA256_BIN = $(firstword $(SHA256))

# Hash everything except the GOMAKE_SHA256 assignment, so the pin can cover the
# file that contains it (see the note above).
DIGEST_FILTER = sed '/^GOMAKE_SHA256[[:space:]]*[?]*=/d'

# =============================================================================
# 🎯 Project Configuration
# =============================================================================
# Project Settings
#
# Capitalize the first letter and turn -/_ separators into spaces. This is done
# with awk rather than `sed -E 's/^(.)/\U\1/'`, because the \U escape is a GNU
# extension that BSD/macOS sed does not support.
PROJECT_NAME ?= $(shell basename "$(CURDIR)" | awk '{ gsub(/[-_]/, " "); print toupper(substr($$0,1,1)) substr($$0,2) }')
DESCRIPTION ?= $(PROJECT_NAME) Project
DISCLAIMER = 47monad | All rights reserved
MAINTAINER = 47monad

# Services
# A service is either a directory under cmd/ (cmd/<name>/main.go or
# cmd/<name>/Makefile) or a single flat package (cmd/main.go), which is used
# as a fallback when no service directories exist.
SERVICE_DIRS := $(notdir $(foreach d,$(wildcard cmd/*),$(if $(wildcard $(d)/.),$(d))))
FLAT_SERVICE ?= $(if $(strip $(SERVICE_DIRS)),,$(if $(wildcard cmd/main.go),main))
GOMAKE_MAIN_GO_ONLY ?= 0
SERVICES ?= $(SERVICE_DIRS) $(FLAT_SERVICE)
SERVICE_PATH = $(if $(filter $(FLAT_SERVICE),$*),cmd,cmd/$*)
SERVICE_TARGETS = $(addprefix build-,$(SERVICES))

# Shell snippet used by the service-scoped recipes: fail with a friendly message
# unless $* is exactly one of the configured SERVICES (literal comparison, no
# regex or substring matching). Unknown names have no lifecycle prerequisites
# (see the Core Build System section), so this runs before any go/deps/generate/
# bake work.
require_service = found=0; for s in $(SERVICES); do [ "$$s" = "$*" ] && found=1; done; [ "$$found" = 1 ] || { $(ERROR) "'$*' is not a valid service."; exit 1; }

# Build Settings
# BUILD_SYSTEM: local, ci
BUILD_SYSTEM ?= local
PARALLEL_JOBS ?= $(shell \
    if command -v nproc >/dev/null 2>&1; then \
        nproc; \
    elif command -v getconf >/dev/null 2>&1; then \
        getconf _NPROCESSORS_ONLN; \
    elif command -v sysctl >/dev/null 2>&1; then \
        sysctl -n hw.ncpu; \
    else \
        echo 1; \
    fi)
ENABLE_PARALLEL := $(if $(filter local,$(strip $(BUILD_SYSTEM))),true,false)

# Job count for the aggregate build's sub-make. Only forced when the caller has
# not chosen one, so a user-supplied `make -jN` is honored and the jobserver is
# not double-forced (which would make make disable jobserver sharing).
BUILD_JOBS = $(if $(filter true,$(ENABLE_PARALLEL)),$(if $(filter -j -j% --jobs%,$(MAKEFLAGS)),,--jobs=$(PARALLEL_JOBS)))

# Version Control
# VERSION_STRATEGY: git, semver, date
VERSION_STRATEGY ?= git
VERSION := $(shell \
    if [ "$(strip $(VERSION_STRATEGY))" = "git" ] && git rev-parse --git-dir > /dev/null 2>&1; then \
        git describe --tags --always --dirty 2>/dev/null || echo "dev"; \
    elif [ "$(strip $(VERSION_STRATEGY))" = "semver" ]; then \
        cat VERSION 2>/dev/null || echo "0.1.0"; \
    else \
        date -u '+%Y%m%d-%H%M%S'; \
    fi)
GIT_COMMIT ?= $(shell git rev-parse --short HEAD 2>/dev/null || echo "unknown")
GIT_BRANCH ?= $(shell git rev-parse --abbrev-ref HEAD 2>/dev/null || echo "unknown")
BUILD_TIME ?= $(shell date -u '+%Y-%m-%d_%H:%M:%S')
BUILD_BY ?= $(shell whoami)

# Go Configuration
GO ?= go
GOPATH ?= $(shell $(GO) env GOPATH)
# Where `go install` places tools: an explicit/inherited GOBIN (environment or
# `go env -w GOBIN`), otherwise the first GOPATH element's bin. Exported so the
# install location and the tool paths below always agree.
GOBIN ?= $(shell \
    if [ -n "$$($(GO) env GOBIN)" ]; then $(GO) env GOBIN; \
    else echo "$$($(GO) env GOPATH | cut -d: -f1)/bin"; fi)
export GOBIN
GOOS ?= $(shell $(GO) env GOOS)
GOARCH ?= $(shell $(GO) env GOARCH)
CGO_ENABLED ?= 0

# Tools & Linters
#
# Tool versions are pinned so installs are reproducible and cannot silently
# pick up a breaking or compromised @latest. Bump them deliberately; Go's
# module checksum database authenticates each downloaded module.
GOLANGCI_LINT_VERSION ?= v2.14.0
GOFUMPT_VERSION ?= v0.12.0
GOVULNCHECK_VERSION ?= v1.8.0
GOLANGCI_LINT ?= $(GOBIN)/golangci-lint
GOFUMPT ?= $(GOBIN)/gofumpt
GOVULNCHECK ?= $(GOBIN)/govulncheck
MOCKERY ?= mockery

# Directories
ROOT_DIR ?= $(shell pwd)
BIN_DIR ?= $(ROOT_DIR)/bin
DIST_DIR ?= $(ROOT_DIR)/dist
DOCS_DIR ?= $(ROOT_DIR)/docs

# Build Configuration
BUILD_TAGS ?= 
EXTRA_TAGS ?=
ALL_TAGS = $(BUILD_TAGS) $(EXTRA_TAGS)

# Linker Flags
#
# Version metadata is injected into the variables declared by VERSION_PKG,
# which defaults to <module>/pkg/version. Override VERSION_PKG if the project
# keeps those variables in a different package.
#
# MODULE_PATH is resolved from go.mod and normalized once; `go list -m` prints
# "command-line-arguments" outside a module, which must not become an -X import
# path, so the -X flags are skipped when no module path is available.
MODULE_PATH ?= $(shell $(GO) list -m 2>/dev/null)
MODULE_PATH := $(strip $(filter-out command-line-arguments,$(MODULE_PATH)))
VERSION_PKG ?= $(MODULE_PATH)/pkg/version

# Strip single quotes from values taken from git refs or the environment so
# they cannot break out of the single-quoted -ldflags argument in the recipe.
# The value is passed to the linker literally; it is never evaluated by a shell.
sanitize = $(subst ',,$(1))

LD_FLAGS += -s -w
ifneq ($(strip $(MODULE_PATH)),)
LD_FLAGS += -X $(VERSION_PKG).Version=$(call sanitize,$(VERSION))
LD_FLAGS += -X $(VERSION_PKG).Commit=$(call sanitize,$(GIT_COMMIT))
LD_FLAGS += -X $(VERSION_PKG).Branch=$(call sanitize,$(GIT_BRANCH))
LD_FLAGS += -X $(VERSION_PKG).BuildTime=$(call sanitize,$(BUILD_TIME))
LD_FLAGS += -X $(VERSION_PKG).BuildBy=$(call sanitize,$(BUILD_BY))
endif

# Performance & Debug Flags
GCFLAGS ?=
ASMFLAGS ?=

# Test Configuration
TEST_TIMEOUT ?= 5m
TEST_FLAGS ?= -v -race -cover
TEST_PACKAGES ?= $(shell $(GO) list ./... | grep -v "mocks")
COVERAGE_OUT ?= coverage.out
COVERAGE_HTML ?= $(DOCS_DIR)/reports/coverage.html
COVERAGE_THRESHOLD ?= 50
BENCH_FLAGS ?= -benchmem
BENCH_TIME ?= 2s
TEST_PATTERN ?= .
SKIP_PATTERN ?=

# Engineering Playbook Checks
#
# A service declares its playbook bundle in .47monad/standards.yaml, for example:
#
#   schema: 1
#   bundle: go-microservice
#   version: 0.5.0
#
# `make check` runs the playbook's convention checks from the cached bundle, so
# local runs match CI. The cache holds one full checkout per released bundle at
# <cache>/go-microservice/<version>. A missing cache is not acquired
# automatically; `check` prints the resolve-bundle command instead.
PLAYBOOK_CACHE ?= $(or $(XDG_CACHE_HOME),$(HOME)/.cache)/47monad/engineering-playbook
PLAYBOOK_BUNDLE_VERSION ?= $(shell awk -F: '/^[[:space:]]*version[[:space:]]*:/ { v = $$2; gsub(/[[:space:]"'"'"']/, "", v); print v; exit }' .47monad/standards.yaml 2>/dev/null)
PLAYBOOK_DIR ?= $(PLAYBOOK_CACHE)/go-microservice/$(PLAYBOOK_BUNDLE_VERSION)
PLAYBOOK_CHECK_ARGS ?=

# Container runtime for Testcontainers
#
# Tests that use Testcontainers need a working container runtime. Docker (or a
# DOCKER_HOST that is already set) needs nothing and is left untouched. Rootful
# Podman works only with the variables set below, so they are detected and
# prefixed to `go test` as TESTCONTAINERS_ENV:
#
#   DOCKER_HOST                                 the rootful podman.sock (the name
#                                               must contain "podman.sock" so
#                                               testcontainers-go picks its
#                                               Podman provider)
#   TESTCONTAINERS_DOCKER_SOCKET_OVERRIDE       the socket path *inside* the VM
#                                               that Ryuk mounts
#   TESTCONTAINERS_RYUK_CONTAINER_PRIVILEGED    Ryuk needs privileges to use that
#                                               socket; Ryuk stays enabled
#
# Rootless Podman is not supported. Detection (POSIX sh) runs once, on first
# use, so non-test targets never pay for it:
#   1. DOCKER_HOST is set                      -> change nothing
#   2. a reachable Docker daemon, not Podman   -> change nothing
#   3. podman is installed and rootful         -> set the three variables
#   4. podman without a rootful socket         -> warn on stderr, change nothing
# Override with TESTCONTAINERS_ENV= (empty) to skip detection. `make test-env`
# prints what was detected.
TESTCONTAINERS_EXPLAIN ?=
# Every line ends in ";" because GNU make 3.81 (macOS) joins the lines of a
# $(shell) argument without a separator.
define detect_container_runtime
explain() { [ -z "$(TESTCONTAINERS_EXPLAIN)" ] || printf '%s\n' "$$*" >&2; };
if [ -n "$${DOCKER_HOST:-}" ]; then explain "DOCKER_HOST is already set: nothing to change"; exit 0; fi;
if command -v docker >/dev/null 2>&1 && docker info >/dev/null 2>&1; then 
	if { docker info; docker version; } 2>/dev/null | grep -qi podman; then explain "docker CLI is backed by Podman"; else explain "Docker daemon reachable: nothing to change"; exit 0; fi;
fi;
if ! command -v podman >/dev/null 2>&1; then explain "no Docker daemon and no podman found: nothing to change"; exit 0; fi;
sock=""; override="";
if [ "$$(uname -s)" = Darwin ]; then 
	if [ "$$(podman machine inspect --format '{{.Rootful}}' 2>/dev/null)" = true ]; then 
		link=$$(readlink /var/run/docker.sock 2>/dev/null);
		case "$$link" in */podman.sock) [ -S "$$link" ] && sock=$$link;; esac;
		[ -n "$$sock" ] || { [ -S "$$HOME/.local/share/containers/podman/machine/podman.sock" ] && sock="$$HOME/.local/share/containers/podman/machine/podman.sock"; };
		override=/var/run/docker.sock;
	fi;
else 
	if [ -S /run/podman/podman.sock ] && [ -r /run/podman/podman.sock ] && [ -w /run/podman/podman.sock ]; then sock=/run/podman/podman.sock; override=$$sock; fi;
fi;
if [ -z "$$sock" ]; then 
	explain "podman found but no rootful socket";
	printf '%s\n' "gomake: Podman detected but no rootful Podman socket was found; running tests unchanged. See 'Container runtime for Testcontainers' in the engineering playbook (docs/backend/golang/microservices/testing-harness.md)." >&2;
	exit 0;
fi;
explain "Podman rootful socket: $$sock";
printf "DOCKER_HOST='unix://%s' TESTCONTAINERS_DOCKER_SOCKET_OVERRIDE='%s' TESTCONTAINERS_RYUK_CONTAINER_PRIVILEGED=true" "$$sock" "$$override";
endef
# Lazily computed once: the first expansion replaces this with its value.
ifeq ($(origin TESTCONTAINERS_ENV),undefined)
TESTCONTAINERS_ENV = $(eval TESTCONTAINERS_ENV := $(shell $(detect_container_runtime)))$(TESTCONTAINERS_ENV)
endif

# =============================================================================
# 🎨 Terminal Colors & Emoji
# =============================================================================
# Colors
BLUE := \033[34m
GREEN := \033[32m
YELLOW := \033[33m
RED := \033[31m
MAGENTA := \033[35m
CYAN := \033[36m
WHITE := \033[37m
BOLD := \033[1m
RESET := \033[0m

# Status Indicators
INFO := printf "$(BLUE)ℹ️  $(RESET)%s \n"
SUCCESS := printf "$(GREEN)✅ $(RESET)%s \n"
WARN := printf "$(YELLOW)⚠️  $(RESET)%s \n"
ERROR := printf "$(RED)❌ $(RESET)%s \n"
WORKING := printf "$(CYAN)🔨 $(RESET)%s \n"
ROCKET := printf "$(GREEN)🚀 $(RESET)%s \n"
TRASH := printf "$(YELLOW)🗑️  $(RESET)%s \n"

# =============================================================================
##@ 🎯 Core Build System
# =============================================================================
# Attach the build prerequisites only to configured services, so an unknown name
# has none and fails in the recipe before any work. SKIP_GENERATE=1 is passed by
# run-<svc> after it has generated explicitly, to avoid generating twice.
$(foreach svc,$(SERVICES),$(eval build-$(svc): $(if $(SKIP_GENERATE),,generate) | $(BIN_DIR)))

.PHONY: build
build: $(BIN_DIR) ## Build all services
	@$(WORKING) "Building project..."
	@if [ -z "$(strip $(SERVICES))" ]; then \
		$(ERROR) "No services found. Expected cmd/<name>/main.go or cmd/main.go."; \
		exit 1; \
	fi
	+@$(MAKE) $(BUILD_JOBS) $(SERVICE_TARGETS)
	@$(SUCCESS) "Build complete!"

.PHONY: build-% 
build-%: ## Build a single service (% = service name)
	@$(require_service)
	@$(INFO) "Building $*..."
	@if [ -f "$(BIN_DIR)/$*" ]; then \
		rm "$(BIN_DIR)/$*"; \
	fi
	@if [ -f "$(SERVICE_PATH)/Makefile" ]; then \
		$(MAKE) -C $(SERVICE_PATH) build; \
	else \
		CGO_ENABLED=$(CGO_ENABLED) \
		$(GO) build -tags '$(ALL_TAGS)' \
			-ldflags '$(strip $(LD_FLAGS))' \
			-gcflags '$(GCFLAGS)' \
			-asmflags '$(ASMFLAGS)' \
			-o $(BIN_DIR)/$* \
			$(if $(filter 1,$(GOMAKE_MAIN_GO_ONLY)),./$(SERVICE_PATH)/main.go,./$(SERVICE_PATH)); \
	fi
	@$(SUCCESS) "$* service was built successfully."

# bake-<svc> is a placeholder hook: it performs no transformation by itself.
# Projects can add prerequisites to it (or define their own bake-<name>) to
# generate service-specific config before dev-<svc> / run-<svc> use it.
.PHONY: bake-%
bake-%: ## Prepare service (% = service name)
	@$(INFO) "Baking config for $* ..."
	@$(SUCCESS) "\n $* config baked successfully."

# =============================================================================
##@ 🧪 Testing & Quality
# =============================================================================
.PHONY: test
test: ## Run tests
	@$(INFO) "Running tests..."
	$(TESTCONTAINERS_ENV) $(GO) test $(TEST_FLAGS) \
		-timeout $(TEST_TIMEOUT) \
		-run '$(TEST_PATTERN)' \
		$(if $(SKIP_PATTERN),-skip '$(SKIP_PATTERN)') \
		$(TEST_PACKAGES)

.PHONY: coverage
coverage: ## Run tests with coverage
	@$(INFO) "Running tests with coverage..."
	$(TESTCONTAINERS_ENV) $(GO) test $(TEST_FLAGS) \
		-timeout $(TEST_TIMEOUT) \
		-coverprofile=$(COVERAGE_OUT) \
		$(TEST_PACKAGES)
	@if [ ! -d $(DOCS_DIR)/reports ]; then \
		mkdir -p $(DOCS_DIR)/reports; \
	fi
	$(GO) tool cover -html=$(COVERAGE_OUT) -o $(COVERAGE_HTML)
	@coverage=$$(go tool cover -func=$(COVERAGE_OUT) | grep total | awk '{print $$3}' | sed 's/%//'); \
	if [ "$${coverage%.*}" -lt "$(COVERAGE_THRESHOLD)" ]; then \
		$(ERROR) "Coverage $${coverage}% is below threshold $(COVERAGE_THRESHOLD)%"; \
		exit 1; \
	fi
	@$(SUCCESS) "Coverage report generated: $(COVERAGE_HTML)"

.PHONY: test-env
test-env: TESTCONTAINERS_EXPLAIN = 1
test-env: ## Show the container runtime detected for tests and the variables set
	@$(INFO) "Container runtime for tests (Testcontainers):"
	@env='$(TESTCONTAINERS_ENV)'; \
	if [ -n "$$env" ]; then printf '%s\n' "$$env" | tr ' ' '\n' | sed 's/^/  /'; \
	else printf '  (no variables set; tests run with the current environment)\n'; fi

.PHONY: lint
lint: ## Run linters
	@$(INFO) "Running linters..."
	$(GOLANGCI_LINT) run
	@$(SUCCESS) "Lint complete!"

.PHONY: fmt
fmt: ## Format code
	@$(INFO) "Formatting code..."
	$(GO) fmt ./...
	$(GOFUMPT) -l -w .
	@$(SUCCESS) "Format complete!"

.PHONY: security
security: ## Run security checks
	@$(INFO) "Running security checks..."
	$(GOVULNCHECK) ./...
	@$(SUCCESS) "Security check complete!"

.PHONY: check
check: ## Run playbook convention checks
	@if [ ! -f ".47monad/standards.yaml" ]; then \
		$(ERROR) "missing .47monad/standards.yaml; declare the playbook bundle and version"; \
		exit 1; \
	fi
	@if [ -z "$(strip $(PLAYBOOK_BUNDLE_VERSION))" ]; then \
		$(ERROR) "no playbook bundle version found in .47monad/standards.yaml; add a 'version:' line"; \
		exit 1; \
	fi
	@if [ ! -d "$(PLAYBOOK_DIR)/tooling" ]; then \
		$(ERROR) "playbook bundle $(PLAYBOOK_BUNDLE_VERSION) is not cached at $(PLAYBOOK_DIR)/tooling"; \
		$(INFO) "acquire it from any engineering-playbook checkout: GOWORK=off go -C <playbook-checkout>/tooling run ./cmd/playbook resolve-bundle --service $(CURDIR) --mode acquire --cache-dir $(PLAYBOOK_CACHE)"; \
		exit 1; \
	fi
	@$(INFO) "Running playbook convention checks (bundle $(PLAYBOOK_BUNDLE_VERSION))..."
	GOWORK=off $(GO) -C "$(PLAYBOOK_DIR)/tooling" run ./cmd/playbook check --root "$(CURDIR)" $(PLAYBOOK_CHECK_ARGS)
	@$(SUCCESS) "Playbook convention checks complete!"

# =============================================================================
##@ 🧹 Cleanup & Maintenance
# =============================================================================
.PHONY: clean
clean: ## Remove build artifacts and generated reports
	@$(TRASH) "Cleaning build artifacts..."
	rm -rf "$(BIN_DIR)" "$(DIST_DIR)"
	rm -f "$(COVERAGE_OUT)"
	rm -rf "$(DOCS_DIR)/reports"
	@$(SUCCESS) "Clean complete!"

.PHONY: clean-all
clean-all: clean ## Remove build artifacts and the global Go build/test caches
	@$(TRASH) "Cleaning the global Go build and test caches..."
	$(GO) clean -cache -testcache
	@$(SUCCESS) "Full clean complete!"

.PHONY: deps
deps: ## Install dependencies
	@$(WORKING) "Installing dependencies..."
	$(GO) mod download
	@$(SUCCESS) "Dependencies installed!"

.PHONY: deps-tidy
deps-tidy: ## Tidy dependencies
	@$(WORKING) "Tidying dependencies..."
	$(GO) mod tidy
	@$(SUCCESS) "Dependencies tidied!"

.PHONY: deps-update
deps-update: ## Update dependencies
	@$(WORKING) "Updating dependencies..."
	$(GO) get -u ./...
	$(GO) mod tidy
	@$(SUCCESS) "Dependencies updated!"

.PHONY: deps-verify
deps-verify: ## Verify dependencies
	@$(INFO) "Verifying dependencies..."
	$(GO) mod verify
	@$(SUCCESS) "Dependencies verified!"

# =============================================================================
##@ 🔄 Development Workflow
# =============================================================================
.PHONY: dev-%
dev-%: ## Start development environment (% = service name)
	@$(require_service)
	@$(INFO) "Starting $* development environment..."
	+@$(MAKE) deps
	+@$(MAKE) bake-$*
	+@$(MAKE) generate
	@$(ROCKET) "Running $*..."
	$(GO) run $(if $(filter 1,$(GOMAKE_MAIN_GO_ONLY)),./$(SERVICE_PATH)/main.go,./$(SERVICE_PATH))

.PHONY: run-%
run-%: ## Run the application (% = service name)
	@$(require_service)
	+@$(MAKE) bake-$*
	+@$(MAKE) generate
	+@$(MAKE) build-$* SKIP_GENERATE=1
	@$(ROCKET) "Running $*..."
	@$(BIN_DIR)/$*

.PHONY: generate
generate: ## Run code generation
	@$(WORKING) "Running code generation..."
	$(GO) generate ./...
	@$(SUCCESS) "Generation complete!"

# =============================================================================
##@ 🛠️ Tools & Utilities
# =============================================================================
.PHONY: tools
tools: ## Install all tools
	@$(INFO) "Preparing installations ..."
	@if [ ! -x "$(GOLANGCI_LINT)" ]; then \
		$(INFO) "Installing golangci-lint $(GOLANGCI_LINT_VERSION)..."; \
		$(GO) install github.com/golangci/golangci-lint/v2/cmd/golangci-lint@$(GOLANGCI_LINT_VERSION) \
			|| { $(ERROR) "failed to install golangci-lint"; exit 1; }; \
		[ -x "$(GOLANGCI_LINT)" ] \
			|| { $(ERROR) "golangci-lint was not installed to $(GOLANGCI_LINT)"; exit 1; }; \
		$(SUCCESS) "golangci-lint was installed successfully"; \
	fi
	@if [ ! -x "$(GOFUMPT)" ]; then \
		$(INFO) "Installing gofumpt $(GOFUMPT_VERSION)..."; \
		$(GO) install mvdan.cc/gofumpt@$(GOFUMPT_VERSION) \
			|| { $(ERROR) "failed to install gofumpt"; exit 1; }; \
		[ -x "$(GOFUMPT)" ] \
			|| { $(ERROR) "gofumpt was not installed to $(GOFUMPT)"; exit 1; }; \
		$(SUCCESS) "gofumpt was installed successfully"; \
	fi
	@if [ ! -x "$(GOVULNCHECK)" ]; then \
		$(INFO) "Installing govulncheck $(GOVULNCHECK_VERSION)..."; \
		$(GO) install golang.org/x/vuln/cmd/govulncheck@$(GOVULNCHECK_VERSION) \
			|| { $(ERROR) "failed to install govulncheck"; exit 1; }; \
		[ -x "$(GOVULNCHECK)" ] \
			|| { $(ERROR) "govulncheck was not installed to $(GOVULNCHECK)"; exit 1; }; \
		$(SUCCESS) "govulncheck was installed successfully"; \
	fi
	@$(SUCCESS) "Tools installed!"

.PHONY: mock
mock: ## Generate mocks
	@$(WORKING) "Generating mocks..."
	$(MOCKERY)
	@$(SUCCESS) "Mocks generated!"

.PHONY: version
version: ## Display version information
	@printf "$(CYAN)Version:$(RESET)    %s \n" '$(call sanitize,$(VERSION))'
	@printf "$(CYAN)Commit:$(RESET)     %s \n" '$(call sanitize,$(GIT_COMMIT))'
	@printf "$(CYAN)Branch:$(RESET)     %s \n" '$(call sanitize,$(GIT_BRANCH))'
	@printf "$(CYAN)Built:$(RESET)      %s \n" '$(call sanitize,$(BUILD_TIME))'
	@printf "$(CYAN)Built by:$(RESET)   %s \n" '$(call sanitize,$(BUILD_BY))'
	@printf "$(CYAN)Go version:$(RESET) %s \n" "$(shell go version | sed 's/^go version //')"

# =============================================================================
##@ 📊 Reporting & Analytics
# =============================================================================
# Expand with $(call require_tool,<path-or-name>) to fail with an actionable
# message when a required external tool is not installed.
require_tool = if [ ! -x "$(1)" ] && ! command -v "$(1)" >/dev/null 2>&1; then $(ERROR) "required tool '$(1)' is not installed; run 'make tools'"; exit 1; fi

.PHONY: report
report: ## Generate project reports
	@$(INFO) "Generating project reports..."
	@$(call require_tool,$(GOLANGCI_LINT))
	@$(call require_tool,$(GOVULNCHECK))
	@mkdir -p $(DOCS_DIR)/reports
	@$(MAKE) coverage
	@$(MAKE) benchmark-report
	@$(MAKE) lint-report
	@$(MAKE) security-report
	@$(SUCCESS) "Reports generated in $(DOCS_DIR)/reports"

.PHONY: benchmark-report
benchmark-report:
	@mkdir -p "$(DOCS_DIR)/reports"
	$(TESTCONTAINERS_ENV) $(GO) test $(BENCH_FLAGS) -bench=. -benchtime=$(BENCH_TIME) $(TEST_PACKAGES) > "$(DOCS_DIR)/reports/benchmark.txt"

.PHONY: lint-report
lint-report:
	@$(call require_tool,$(GOLANGCI_LINT))
	@mkdir -p "$(DOCS_DIR)/reports"
	$(GOLANGCI_LINT) run --output.checkstyle.path="$(DOCS_DIR)/reports/lint-checkstyle.xml"

.PHONY: security-report
security-report:
	@$(call require_tool,$(GOVULNCHECK))
	@mkdir -p "$(DOCS_DIR)/reports"
	$(GOVULNCHECK) -json ./... > "$(DOCS_DIR)/reports/security.json"

# =============================================================================
# 📁 Directory Creation
# =============================================================================
$(BIN_DIR) $(DIST_DIR) $(DOCS_DIR):
	mkdir -p $@

# =============================================================================
##@ 🔁 Self
# =============================================================================
.PHONY: self-update
self-update: ## Update GoMake from the pinned upstream revision
	@echo "Updating $$SELF_FILE from $$GOMAKE_REPO@$$GOMAKE_REF..."
	@dest="$$SELF_FILE"; \
	case "$$GOMAKE_REF" in \
		"") $(ERROR) "GOMAKE_REF is empty"; exit 1;; \
		*[!A-Za-z0-9._/-]*) $(ERROR) "GOMAKE_REF '$$GOMAKE_REF' contains unsupported characters"; exit 1;; \
		main|master|HEAD|trunk|develop|development|refs/heads/*) \
			$(ERROR) "GOMAKE_REF '$$GOMAKE_REF' looks like a moving branch; pin a tag or a full commit SHA"; \
			exit 1;; \
	esac; \
	stage_dir=$$(dirname "$$dest"); \
	[ -d "$$stage_dir" ] || { $(ERROR) "staging directory '$$stage_dir' does not exist"; exit 1; }; \
	tmp=$$(mktemp "$$dest.XXXXXX") || { $(ERROR) "could not create a staging file next to '$$dest'"; exit 1; }; \
	trap 'rm -f "$$tmp"' EXIT; \
	trap 'rm -f "$$tmp"; exit 130' INT TERM; \
	url="https://raw.githubusercontent.com/$$GOMAKE_REPO/$$GOMAKE_REF/Makefile"; \
	curl --proto '=https' --tlsv1.2 -sSfL "$$url" -o "$$tmp" || { $(ERROR) "download failed: $$url"; exit 1; }; \
	if [ ! -s "$$tmp" ]; then $(ERROR) "downloaded file is empty"; exit 1; fi; \
	if ! grep -q '[.]DEFAULT_GOAL' "$$tmp"; then $(ERROR) "downloaded file does not look like GoMake"; exit 1; fi; \
	assignments=$$(grep -cE '^[[:space:]]*(override[[:space:]]+|export[[:space:]]+)?GOMAKE_SHA256[[:space:]]*[?:+]?=' "$$tmp"); \
	literal=$$(grep -cE '^GOMAKE_SHA256[[:space:]]*\?=[[:space:]]*[0-9a-f]{64}[[:space:]]*$$' "$$tmp"); \
	if [ "$$assignments" != 1 ] || [ "$$literal" != 1 ]; then \
		$(ERROR) "downloaded GOMAKE_SHA256 must be exactly one literal 64-hex assignment"; \
		exit 1; \
	fi; \
	embedded=$$(sed -nE 's/^GOMAKE_SHA256[[:space:]]*\?=[[:space:]]*//p' "$$tmp"); \
	command -v "$(SHA256_BIN)" >/dev/null 2>&1 || { $(ERROR) "no SHA-256 tool found (need sha256sum or shasum)"; exit 1; }; \
	actual=$$($(DIGEST_FILTER) "$$tmp" | $(SHA256) | awk '{print $$1}'); \
	case "$$actual" in ''|*[!0-9a-f]*) $(ERROR) "could not compute the filtered SHA-256 of the download"; exit 1;; esac; \
	if [ $${#actual} -ne 64 ]; then $(ERROR) "computed filtered digest is not a 64-character SHA-256"; exit 1; fi; \
	if [ "$$embedded" != "$$actual" ]; then \
		$(ERROR) "downloaded pin does not match its own filtered digest"; \
		$(ERROR) "embedded $$embedded"; \
		$(ERROR) "computed $$actual"; \
		exit 1; \
	fi; \
	if [ -n "$$GOMAKE_SHA256" ]; then \
		case "$$GOMAKE_SHA256" in *[!0-9a-f]*) $(ERROR) "GOMAKE_SHA256 is not a literal SHA-256 digest"; exit 1;; esac; \
		if [ $${#GOMAKE_SHA256} -ne 64 ]; then $(ERROR) "GOMAKE_SHA256 must be a 64-character SHA-256 digest"; exit 1; fi; \
		if [ "$$actual" != "$$GOMAKE_SHA256" ]; then \
			$(ERROR) "checksum mismatch for $$GOMAKE_REPO@$$GOMAKE_REF (filtered digest, excluding the GOMAKE_SHA256 line)"; \
			$(ERROR) "expected $$GOMAKE_SHA256"; \
			$(ERROR) "got      $$actual"; \
			exit 1; \
		fi; \
	elif [ "$$GOMAKE_ALLOW_UNVERIFIED" != "1" ]; then \
		$(WARN) "GOMAKE_SHA256 is not pinned; refusing unverified update."; \
		$(INFO) "filtered sha256: $$actual"; \
		$(INFO) "re-run as: make self-update GOMAKE_SHA256=$$actual"; \
		$(INFO) "or, at your own risk: make self-update GOMAKE_ALLOW_UNVERIFIED=1"; \
		exit 1; \
	fi; \
	mode=""; \
	if [ -e "$$dest" ]; then \
		mode=$$(stat -c '%a' "$$dest" 2>/dev/null || stat -f '%Lp' "$$dest" 2>/dev/null); \
		[ -n "$$mode" ] || { $(ERROR) "could not read the permissions of '$$dest'"; exit 1; }; \
		chmod "$$mode" "$$tmp" || { $(ERROR) "could not preserve the permissions of '$$dest'"; exit 1; }; \
	fi; \
	if cmp -s "$$tmp" "$$dest"; then \
		$(SUCCESS) "$$dest is already up to date."; \
		exit 0; \
	fi; \
	mv "$$tmp" "$$dest" || { $(ERROR) "failed to replace '$$dest'"; exit 1; }; \
	$(SUCCESS) "Updated $$dest from $$GOMAKE_REPO@$$GOMAKE_REF (filtered digest verified)."

.PHONY: self-checksum
self-checksum: ## Print the filtered checksum to pin as GOMAKE_SHA256
	@command -v "$(SHA256_BIN)" >/dev/null 2>&1 || { $(ERROR) "no SHA-256 tool found (need sha256sum or shasum)"; exit 1; }
	@$(DIGEST_FILTER) "$$SELF_FILE" | $(SHA256) | awk '{print $$1}'

# =============================================================================
##@ 💡 Help
# =============================================================================
.PHONY: help
help: ## Show this help message
	@printf "$(CYAN)$(BOLD)%s$(RESET) - %s \n" "$(PROJECT_NAME)" "$(DESCRIPTION)"
	@printf "$(WHITE)Maintained by %s$(RESET) \n \n" "$(MAINTAINER)"
	@printf "$(RED)Service list: $(RESET) %s \n\n" "$(SERVICES)"
	@printf "$(CYAN)$(BOLD)Available targets:$(RESET) \n"
	@ml="$(strip $(MAKEFILE_LIST))"; \
	if [ -f "$$ml" ]; then set -- "$$ml"; else set -- $${ml:-/dev/null}; fi; \
	awk 'BEGIN {FS = ":.*##"; printf ""} \
		/^[a-zA-Z_%-]+:.*?##/ { printf "  $(BLUE)* %-20s$(RESET) %s\n", $$1, $$2 } \
		/^##@/ { printf "\n$(MAGENTA)%s$(RESET)\n", substr($$0, 5) } ' "$$@"
	@printf "\n $(YELLOW)$(BOLD) ** %s ** $(RESET) \n" "$(DISCLAIMER)"


.DEFAULT_GOAL := help
