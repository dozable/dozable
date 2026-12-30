# Dozable — the `doz` command and the DozableKit Swift package (macOS on Apple silicon only).
#
# `swift build && swift test` at the root is the whole story for a consumer. These targets add
# what is easy to get wrong by hand: the build-system pin, the ENTITLED VM integration run, the
# committed guest binaries, the release, and the update feed. `make help` lists them.

NCPU := $(shell sysctl -n hw.logicalcpu 2>/dev/null || nproc)
JOBS ?= 8

# Xcode 27's SwiftPM defaults to the `swiftbuild` engine; probe rather than hardcode, so this is a
# no-op on a toolchain that already defaults to `native` (same probe as every workspace repo).
SWIFT_BUILD_SYSTEM := $(shell h=$$(swift build --help 2>/dev/null); \
	echo "$$h" | grep -q -- '--build-system' \
	  && echo "$$h" | grep -qE 'default: *swiftbuild' \
	  && echo "$$h" | grep -qE '^[[:space:]]*native' \
	  && echo '--build-system native')

# ── VM integration (needs com.apple.security.virtualization) ─────────────────
# The test host is an executable (not an XCTest bundle) because only a signed executable can
# carry the entitlement. VMTEST_STORE is a SCRATCH store — never an app's storage root.
VMTEST_BIN     := .build/debug/doz-vmtest
VMTEST_STORE  ?= $(or $(TMPDIR),/tmp/)doz-vmtest-store
VMTEST_ARGS   ?= all
# The watchdog: a hang (a VM op that never completes) fails the run instead of wedging it.
VMTEST_TIMEOUT ?= 420
# The pinned kernel's cache. Empty: under the store. CI sets a persistent directory under the
# runner's home so the ~600 MB release archive is fetched once per host, not once per run.
KERNEL_CACHE  ?=
export DOZ_KERNEL_CACHE := $(KERNEL_CACHE)

DECKHOLD_OUT := Guest/deckhold/out/deckhold
DECKHOLD_RES := Sources/DozableKit/Resources/deckhold

DOZNET_OUT := Guest/doznet/out/doznet
DOZNET_RES := Sources/DozableKit/Resources/doznet

DOZVIEW_OUT := Guest/dozview/out/dozview
DOZVIEW_RES := Sources/DozableKit/Resources/dozview

TMUX_OUT := Guest/tmux/out/tmux
TMUX_RES := Sources/DozableKit/Resources/tmux

DOZCHAT_OUT := Guest/dozchat/out/dozchat
DOZCHAT_RES := Sources/DozableKit/Resources/dozchat
DOZCHAT_MAC := .build/dozchat-mac/dozchat-mac

# ── The doz CLI (585) ──────────────────────────────────────────────────────
# `make cli` builds the debug binary and signs it with the virtualization entitlement (an unsigned
# doz runs every command but cannot boot a VM). `make install-cli PREFIX=~/.local` builds
# release and installs <PREFIX>/libexec/doz/{doz, the resource bundle} with <PREFIX>/bin/doz
# a symlink (the guest binaries are found beside the resolved executable).
CLI_BIN        := .build/debug/doz
PREFIX        ?= $(HOME)/.local
# The CLI's VM integration suite drives the REAL signed binary from separate processes, in a
# SCRATCH store (never ~/Library/Application Support/doz).
CLITEST_STORE ?= $(or $(TMPDIR),/tmp/)doz-clitest-store
# 588: the Claude-credentials suite's scratch store (the claude-code image is cloned from the vmtest store).
CLAUDETEST_STORE ?= $(or $(TMPDIR),/tmp/)doz-claudetest-store
# 593: templates and duplicates on pi (images seeded from the vmtest store when there).
TEMPLATES_STORE ?= $(or $(TMPDIR),/tmp/)doz-templates-store

# ── Documentation site (589) ──────────────────────────────────────────────────
# Built directly with `xcrun docc` — no swift-docc-plugin dependency: Scripts/audit.sh's dependency
# allowlist (step 3) checks every `.package(url:)` in Package.swift, and the plugin needs one for a
# build-time-only tool on a package whose whole point is a short, audited dependency list.
# `swift package dump-symbol-graph` is a first-class SwiftPM subcommand, so this needs nothing the
# plugin would add.
DOCC_CATALOG      := Sources/DozableKit/DozableKit.docc
DOCC_SYMBOLS_ALL  := .build/out/symbolgraph
DOCC_SYMBOLS_LIB  := .build/docc-symbolgraph-lib
DOCC_OUT         ?= .docc-build
DOCC_BASE_PATH   ?= /DozableKit/
DOCC_PREVIEW_PORT ?= 8000

.PHONY: help build test test-shards-check publish-docs test-chat-conformance chat-markdown-check app app-dev test-cli-app test-cli-alwayson test-cli-chat test-cli-workspace test-cli-workspace-vm test-cli-timeline test-cli-timeline-vm test-cli-bots test-cli-macs test-cli-skill test-cli-daemontest-cli-helper test-cli-startup test-cli-ping test-cli-exectimeout test-cli-sessionsend test-cli-host test-cli-attention test-cli-outdated test-cli-suspend test-cli-ref test-cli-fence test-cli-keychainlocked deckhold-mac deckhold-mac-check dozchat-mac dozchat-linux-x86_64 dozchat-check dozchat dozchat-verify css-lint css-perf dashboard-walk recipes test-safety test-updates test-recipe-catalogue test-community-recipes publish-recipes doz-update-keys publish promote audit audit-resolved web-assets web-assets-check templates templates-check canonical-expected test-cli-onboarding test-cli-terminal test-cli-hoststop test-cli-agentsudo test-cli-points test-cli-timezone test-cli-sessions test-cli-images test-cli-bases test-cli-permissions test-cli-clipboard test-cli-browser test-cli-ports test-cli-openfiles test-cli-files test-cli-github test-cli-codex test-cli-try test-cli-agents profile-agents recipe-check agent-currency recipe-audit test-recipe-audit test-cli-access test-cli-tools test-cli-dotfiles tools-fixture test-cli-quickadd test-cli-projectwizard test-cli-tmux pullbench test-vm test-vm-agents test-vm-network test-vm-hardening test-vm-lineage prev-cli test-vm-upgrade vmtest-host kernel deckhold deckhold-snapshot-check deckhold-status-check deckhold-grid-check deckhold-verify doznet doznet-verify dozview dozview-verify tmux tmux-verify sound-kernel test-cli-tmux38 test-vm-ignore test-vm-agentwrite test-vm-cwd test-vm-status test-cli-grids cli install-cli test-cli test-vm-claude test-vm-templates docs docs-preview docs-drift-check release bump bump-minor

help: ## Show this help
	@grep -hE '^[a-z-]+:.*?## ' $(MAKEFILE_LIST) | sed 's/:.*## /\t/' | expand -t 22

build: ## Build every product (and the VM test host)
	swift build $(SWIFT_BUILD_SYSTEM) -j $(JOBS)

# ── Test safety BY DEFAULT ───────────────────────────────────────────────────
# Every test target runs with the seams that keep it off this Mac's real Dozable: no look at the Mac's Claude
# login, accounts' secrets in the daemon's memory (never the login keychain), a scratch Codex home, and a
# scratch settings file (XDG_CONFIG_HOME) whose store.path and defaults.projects_dir point at scratch
# folders — so a test that forgets --store cannot reach the default store, and a new sandbox's workspace is
# never made under ~/Developer. DOZ_TEST_GUARD=1 arms the guard in the code (`TestSafety`): a test host that
# would still resolve the default store, the real ~/.codex or the keychain's Claude Code item STOPS.
# These are forced (a stray value in the environment does not weaken them). The ONE way out is explicit:
# `make test-vm-claude DOZ_TEST_REAL_MAC=1` (e.g. to add this Mac's own Claude login, read-only).
TEST_SCRATCH ?= $(or $(TMPDIR),/tmp/)doz-test
TEST_XDG     ?= $(TEST_SCRATCH)-xdg
TEST_TARGETS := test test-shards-check test-vm test-vm-% test-cli test-cli-% test-chat-conformance test-updates test-recipe-catalogue test-community-recipes kernel pullbench prev-cli recipes sound-kernel
ifneq ($(DOZ_TEST_REAL_MAC),1)
$(TEST_TARGETS): export DOZ_TEST_GUARD := 1
$(TEST_TARGETS): export DOZ_TEST_NO_MAC_LOGIN := 1
$(TEST_TARGETS): export DOZ_TEST_CREDENTIALS := memory
$(TEST_TARGETS): export DOZ_TEST_CODEX_HOME := $(TEST_SCRATCH)-codex-home
$(TEST_TARGETS): export XDG_CONFIG_HOME := $(TEST_XDG)
endif
# 693: the daemon is always on by default (daemon.always_on) and its idle timeout's default is 0 (never). A test daemon
# must never outlive its suite: every test target turns always-on OFF (forced) and keeps the idle exit the suites were
# written against — 5 minutes, unless the run sets DOZ_DAEMON_IDLE (each suite's own harness sets its own as before). The
# suites that test always-on set DOZ_DAEMON_ALWAYS_ON=on for their own daemons only.
$(TEST_TARGETS): export DOZ_DAEMON_ALWAYS_ON := off
$(TEST_TARGETS): export DOZ_DAEMON_IDLE := $(or $(DOZ_DAEMON_IDLE),5)
# 694: the daemon's login item. No test run ever touches the real ~/Library/LaunchAgents or runs the real launchctl:
# every test target gets a SCRATCH agents folder and a launchctl that refuses everything (forced, like the rest — and
# outside the REAL_MAC block: even a run against this Mac's login never writes a login item). `TestSafety` stops a guarded
# process that would reach either anyway. `make test-cli-daemon` sets its own (a recording fake, a folder of its own).
$(TEST_TARGETS): export DOZ_TEST_LAUNCH_AGENTS_DIR := $(TEST_SCRATCH)-launchagents
$(TEST_TARGETS): export DOZ_TEST_LAUNCHCTL := $(CURDIR)/Scripts/launchctl-refuse.sh
# The menu bar app: no test run ever installs into, removes from or looks in /Applications or ~/Applications — a SCRATCH
# folder for every test target (forced, outside the REAL_MAC block like the login item's). `TestSafety` stops a guarded
# `doz app install|uninstall` that would reach a real one anyway.
$(TEST_TARGETS): export DOZ_TEST_APPLICATIONS_DIR := $(TEST_SCRATCH)-applications
# Chat's delivery into Claude Code sessions: no test run ever hands the chat server the real ~/.claude/sessions (a real
# session's record, key or socket) — a SCRATCH sessions folder for every test target (forced, outside the REAL_MAC block).
# `TestSafety` stops a guarded daemon that would still name the real one.
$(TEST_TARGETS): export DOZ_TEST_CLAUDE_SESSIONS := $(TEST_SCRATCH)-claude-sessions
# 838: the web asset compiler as the refusal tests run it — compiled once (swiftc -O), kept here by the script's sha256.
$(TEST_TARGETS): export DOZ_TEST_WEB_COMPILER_DIR := $(TEST_SCRATCH)-webc

# The scratch settings file every test target starts from (written once; a test that changes it keeps its own).
test-safety:
	@if [ "$(DOZ_TEST_REAL_MAC)" = 1 ]; then echo "note: DOZ_TEST_REAL_MAC=1 — the test-safety defaults are OFF for this run"; exit 0; fi; \
	mkdir -p "$(TEST_SCRATCH)-codex-home" "$(TEST_XDG)/doz" "$(TEST_SCRATCH)-store" "$(TEST_SCRATCH)-projects"; \
	f="$(TEST_XDG)/doz/doz.toml"; \
	grep -qE '^path = "/' "$$f" 2>/dev/null && grep -qE '^projects_dir = "/' "$$f" 2>/dev/null || \
	  printf '[store]\npath = "%s"\n\n[defaults]\nprojects_dir = "%s"\n' "$(TEST_SCRATCH)-store" "$(TEST_SCRATCH)-projects" > "$$f"

# 835: SHARD=K/N runs only shard K of N (CI runs the 4 on separate runners — never --parallel): the suites are placed
# by Scripts/test-shards.json (balanced from a CI log's timings; a suite it does not name, by a hash of its name), the
# shard's filter computed from `swift test list` — so every test runs in exactly one shard. `make test-shards-check`
# proves it (union = every listed test, disjoint); 838: so does every `make test SHARD=K/N`, from the one list it makes
# anyway (CI's shards — a second `swift test list` cost ~13 s).
TEST_LIST = $(TEST_SCRATCH)-list.txt
test: test-safety web-assets-check templates-check css-lint ## Unit tests — no VM, no entitlement (never --parallel); first, the web assets' and the templates' drift checks and the CSS check (FILTER=Suite runs the matching tests only; SHARD=K/N one CI shard)
ifneq ($(SHARD),)
	@if [ -n "$(FILTER)" ]; then echo "x SHARD and FILTER together: pick one" >&2; exit 2; fi
	swift test list $(SWIFT_BUILD_SYSTEM) -j $(JOBS) > "$(TEST_LIST)"
	python3 Scripts/test-shards.py check --list "$(TEST_LIST)" --shards $(lastword $(subst /, ,$(SHARD)))
	f="$$(python3 Scripts/test-shards.py filter '$(SHARD)' --list "$(TEST_LIST)")" && \
	  echo "shard $(SHARD): $$(printf '%s' "$$f" | awk -F'|' '{print NF}') suites (or tests of a split suite)" && \
	  swift test $(SWIFT_BUILD_SYSTEM) -j $(JOBS) --filter "$$f"
else
	swift test $(SWIFT_BUILD_SYSTEM) -j $(JOBS) $(if $(FILTER),--filter '$(FILTER)',)
endif

test-shards-check: test-safety ## Every unit test is in exactly one of the SHARDS (4) CI shards: the union is `swift test list`, disjoint
	swift test list $(SWIFT_BUILD_SYSTEM) -j $(JOBS) > "$(TEST_LIST)"
	python3 Scripts/test-shards.py check --list "$(TEST_LIST)" --shards $(or $(SHARDS),4)

# The chat server's outside-in gate (docs/engineering/chat.md): the reference's conformance runner — private, pinned by
# Tests/Conformance/RUNNER — starts `doz chat serve` once per check on 127.0.0.1 in scratch folders it makes; every check in
# Tests/Conformance/expected-green.txt must PASS. Without the runner it prints "conformance: not run (private runner)" and
# passes (CI, contributors). CHECKS='TestS1_' runs a subset.
test-chat-conformance: cli ## The chat server against the private conformance runner (skipped without it); the ratchet in Tests/Conformance
	Scripts/chat-conformance.sh

# 647: the dashboard's stylesheet. css-lint (no browser, in `make test`) keeps the rules of app.css — no :has(), no
# universal right-most key, no capitals-only labels, no literal colour outside :root, no literal px spacing, no twin
# selectors, no blank runs (Scripts/css-lint.swift says why each). css-perf (a real headless Chrome on a scratch store and
# a scratch profile — standalone: it needs Chrome and takes a minute) walks a fixed path and compares the style cost with
# Tests/Fixtures/css-perf-baseline.json; `make css-perf ARGS=--write-baseline` records a new one.
css-lint: ## The stylesheet's rules (app.css) — no browser; part of make test
	swift Scripts/css-lint.swift

css-perf: cli ## The stylesheet's cost in a real headless Chrome against the baseline (scratch store and profile; ARGS=--write-baseline)
	node Scripts/css-perf.mjs $(ARGS)

# The dashboard's shell walked in a real headless Chrome (Scripts/dashboard-walk.mjs; standalone, like css-perf): a scratch
# store, settings and Chrome profile under /tmp/doz-dashboard-walk, an OS-chosen port, the sign-in link never printed, chat
# off, no VM. Home, the sidebar's parts, every old address, This Mac's links, Loose agents and Agents / Bots against the CLI,
# and that looking starts no daemon.
dashboard-walk: cli ## The dashboard's shell, a workspace's page, Agents with the leak sweep, the New workspace wizard and Add a worker with the isolation guide, a workspace's lifecycle dialogs (chat on, OS-chosen ports, a FAKE claude, a scratch Bin) in a real headless Chrome (scratch store and profile; nothing on screen; SHOTS=/tmp/DIR keeps pictures)
	node Scripts/dashboard-walk.mjs

# Chat's Markdown renderer in a real headless Chrome (a scratch profile, Scripts/chrome-launch.mjs) over the corpus in
# Tests/Fixtures/chat-markdown-*.json; ARGS=--update records the expectations (review every changed line). Not in `make test`.
chat-markdown-check: ## Chat's Markdown corpus in headless Chrome (ARGS=--update rewrites the expectations)
	node Scripts/chat-markdown-check.mjs $(ARGS)

# 617: the agent recipes. Sources/DozableKit/Recipes/agents/VENDOR/PRODUCT.yaml is what people edit (schema 2 —
# docs/recipes/RECIPE-FORMAT.md); Recipes/compiled/PRODUCT.json is each one as JSON (DozableKit embeds it and never
# parses YAML) and is COMMITTED. `make test` fails when they differ (RecipeSourceTests).
recipes: test-safety ## Compile the YAML recipes to Recipes/compiled/ (commit the result)
	DOZ_WRITE_RECIPES=1 swift test $(SWIFT_BUILD_SYSTEM) -j $(JOBS) --filter 'RecipeSourceTests|RecipeSchemaTests'

# 590: `doz ui`'s front end. WebSource/ is what people edit; Resources/Web is generated from it
# (content-hashed, digest manifest) and COMMITTED. The check fails when they differ — run by `make
# test` and Scripts/audit.sh (CI runs both), so a stale bundle cannot ship.
web-assets: ## Regenerate Sources/DozableWeb/Resources/Web from WebSource/ (commit the result)
	swift Scripts/build-web-assets.swift

web-assets-check: ## Fail when the committed web assets are not exactly what WebSource/ builds
	swift Scripts/build-web-assets.swift --check

# canonical/ is the one source of the workspace models (canonical/README.md): the templates doz carries are GENERATED from
# it into Sources/DozableKit/Resources/templates (committed, like Resources/Web); CanonicalWorkspaceTests is the drift test.
templates: ## Regenerate Sources/DozableKit/Resources/templates from canonical/ (commit the result)
	Scripts/canonical-templates.sh

templates-check: ## Fail when the shipped workspace templates are not exactly what canonical/ makes
	Scripts/canonical-templates.sh --check

canonical-expected: ## Regenerate canonical/workspace/*/expected/ (the drawing doz ui hands the renderer) — commit the result
	DOZ_CANONICAL_WRITE=1 $(MAKE) test FILTER=CanonicalWorkspaceTests

audit: ## Neutrality audit: import allowlist, one remote dependency, no host brand
	@Scripts/audit.sh

vmtest-host: test-safety ## Build the VM test host and ad-hoc sign it with the virtualization entitlement
	swift build $(SWIFT_BUILD_SYSTEM) -j $(JOBS) --product doz-vmtest
	codesign --force --sign - --entitlements Scripts/vmtest.entitlements $(VMTEST_BIN)

test-vm-agents: vmtest-host ## 579 agent images: bake claude-code + pi (cold: minutes, network), full agent suite
	perl -e 'alarm shift; exec @ARGV' 2400 $(VMTEST_BIN) agents --store "$(VMTEST_STORE)"

test-vm-network: vmtest-host ## 580 proxied network: no NIC, policy, DNS, UDP, credentials, CA, bake preset, sleep → wake (network, claude-code image)
	perl -e 'alarm shift; exec @ARGV' 1800 $(VMTEST_BIN) network --store "$(VMTEST_STORE)"

test-vm-hardening: vmtest-host ## 583 regression tests: discard → cold boot (e2fsck), 200 hibernate cycles with flat threads/fds/footprint, 16 concurrent wakes (HARDENING=discard|leak|concurrent for one)
	perl -e 'alarm shift; exec @ARGV' 2400 $(VMTEST_BIN) hardening $(HARDENING) --store "$(VMTEST_STORE)"

# 587's item 10 (a sandbox hibernated by the v0.4.0 test host, built from the tag, woken here) was
# retired by 592: the rename kept no backward compatibility (owner ruling), so an older release's
# store is not expected to wake. The journal-less e2fsck path it also covered is `lineage nojournal`.
test-vm-lineage: vmtest-host ## 587 image lineage: warm-base bakes, journal, discard, sync, accounting, reclaim, rederive, children (LINEAGE=part)
	perl -e 'alarm shift; exec @ARGV' 3600 $(VMTEST_BIN) lineage $(LINEAGE) --store "$(VMTEST_STORE)"

# 591: an update never costs a sleeping sandbox its sessions. The PREVIOUS release's `doz` sleeps
# sandboxes in a scratch store, and this build must wake them with their sessions. Also: a running
# host's program overwritten in place (the 591 incident), and an idle host replaced by an update.
# PREV_TAG is the latest release tag this branch descends from that IS a release of THIS layout (its tree has
# Sources/DozableKit); it is built once from the tag (git archive, no checkout touched) into PREV_DIR.
# 0.37 (630, the Dozable rename): breaking by owner ruling ("NO MIGRATION ; breaking changes all the way") — a new
# store (~/Library/Application Support/doz), new settings dir, new guest paths and image names — so no earlier
# release's sandboxes are expected to wake under it. Until the first tag with Sources/DozableKit exists (v0.37.0),
# the "previous" build is a COPY of this one (a reinstall of the same version), exactly as at 592: the
# sessions-survive-an-update wake, the in-place overwrite incident and the replaced-host idle exit all still run;
# only the cross-version part waits for that tag.
PREV_TAG      ?= $(shell for t in $$(git tag --list 'v[0-9]*' --sort=-v:refname --merged HEAD 2>/dev/null); do \
                   git cat-file -e "$$t:Sources/DozableKit" 2>/dev/null && { echo "$$t"; break; }; done)
ifneq ($(PREV_TAG),)
PREV_DIR      ?= $(or $(TMPDIR),/tmp/)doz-$(PREV_TAG)-cli
PREV_BIN      := $(PREV_DIR)/.build/debug/doz
else
PREV_DIR      ?= $(or $(TMPDIR),/tmp/)doz-self-prev-cli
PREV_BIN      := $(PREV_DIR)/doz
endif
UPGRADE_STORE ?= $(or $(TMPDIR),/tmp/)doz-upgrade-store

prev-cli: cli ## Build + sign the previous DozableKit release's doz from its tag (once, into PREV_DIR) — or copy this build when there is none
	@if [ -z "$(PREV_TAG)" ]; then \
	  echo "prev-cli: no DozableKit release below HEAD yet (v0.36 and older are the pre-rename layout — not compatible, owner ruling 630); the previous build is a copy of this one"; \
	  mkdir -p "$(PREV_DIR)" && cp "$(CLI_BIN)" "$(PREV_DIR)/.doz.new" && mv -f "$(PREV_DIR)/.doz.new" "$(PREV_BIN)" && \
	  cp -R .build/debug/DozableKit_DozableKit.bundle .build/debug/DozableKit_DozableWeb.bundle "$(PREV_DIR)/" ; \
	elif [ ! -x "$(PREV_BIN)" ]; then \
	  rm -rf "$(PREV_DIR)" && mkdir -p "$(PREV_DIR)" && git archive $(PREV_TAG) | tar -x -C "$(PREV_DIR)" && \
	  (cd "$(PREV_DIR)" && swift build $(SWIFT_BUILD_SYSTEM) -j $(JOBS) --product doz) ; fi
	codesign --force --sign - --entitlements Scripts/doz.entitlements $(PREV_BIN)
	@# doz reads its version from a VERSION beside it (as `make cli` does for this build): the tag's own.
	@if [ -n "$(PREV_TAG)" ]; then cp "$(PREV_DIR)/VERSION" "$(PREV_DIR)/.build/debug/VERSION"; fi

test-vm-upgrade: cli vmtest-host prev-cli ## 591 upgrade: the previous DozableKit release (or a copy of this build) sleeps lab + pi sandboxes (sessions, markers), this build wakes them; the running host's program overwritten in place; an idle host replaced by an update
	perl -e 'alarm shift; exec @ARGV' 3600 $(VMTEST_BIN) upgrade --old $(PREV_BIN) --doz $(CLI_BIN) --store "$(UPGRADE_STORE)" --entitlements Scripts/doz.entitlements

kernel: vmtest-host ## Fetch + verify the pinned Linux kernel into the cache (KERNEL_CACHE=dir; no VM)
	perl -e 'alarm shift; exec @ARGV' 900 $(VMTEST_BIN) kernel --store "$(VMTEST_STORE)"

test-vm-ignore: vmtest-host ## 599g workspace rules: .dozignore lock/hide + .dozreadonly through the guest view across boot, pause, sleep, hibernate and a three-process restore; live reload, case folding, a killed daemon, no rule file = no daemon, a rule file appearing, the cost; then test-vm-agentwrite
	perl -e 'alarm shift; exec @ARGV' 1800 $(VMTEST_BIN) ignore --store "$(VMTEST_STORE)"
	perl -e 'alarm shift; exec @ARGV' 900 $(VMTEST_BIN) agent-write --store "$(VMTEST_STORE)"

test-vm-agentwrite: vmtest-host ## The agent (a non-root image user) writes shared workspaces through the view — Dozable-made, 755/644, 700/600, a rules view; git; rules still refused; after sleep and hibernate (bakes a small Alpine image once per store; network)
	perl -e 'alarm shift; exec @ARGV' 900 $(VMTEST_BIN) agent-write --store "$(VMTEST_STORE)"

test-vm-cwd: vmtest-host ## BUG cwd-after-wake: a program whose cwd is in /workspace keeps it across sleep, hibernate and a restore into a new process (the raw share as the control); the passthrough view's cost
	perl -e 'alarm shift; exec @ARGV' 1200 $(VMTEST_BIN) cwd-wake --store "$(VMTEST_STORE)"
	perl -e 'alarm shift; exec @ARGV' 900 $(VMTEST_BIN) agent-write --store "$(VMTEST_STORE)"

test-cli-helper: ## 675: the helper build as an app gets it (dist/…-helper.tar.gz from make release FLAVOUR=helper, or HELPER_TARBALL=) — the layout, copied into a fake .app, an EMPTY store boots a lab VM with the kernel it carries (no download)
	Scripts/helper-smoke.sh $(HELPER_TARBALL)

test-vm: vmtest-host ## VM integration suite (entitled host, watchdog, scratch store; VMTEST_ARGS=lifecycle|crash)
	perl -e 'alarm shift; exec @ARGV' $(VMTEST_TIMEOUT) $(VMTEST_BIN) $(VMTEST_ARGS) --store "$(VMTEST_STORE)"

cli: ## Build the doz CLI and sign it with the virtualization entitlement (.build/debug/doz)
	swift build $(SWIFT_BUILD_SYSTEM) -j $(JOBS) --product doz
	codesign --force --sign - --entitlements Scripts/doz.entitlements $(CLI_BIN)
	@# 602: stamp the repo's VERSION beside the binary, exactly as a release carries it
	@# (`ReleaseStamp` reads `VERSION` beside the resolved executable) — otherwise this build reports
	@# `DozableCommand.builtVersion`, which no feature remembers to bump (0.11.0 at 0.23.0).
	cp VERSION "$(dir $(CLI_BIN))VERSION"
	@# The manual this build carries (`doz docs`; EmbeddedManual): docs/manual made into manual/ beside doz, as a release
	@# carries it, and the shipped skill's manual links stamped with this version.
	python3 Scripts/manual-bundle.py --out "$(dir $(CLI_BIN))manual" --version "$$(cat VERSION)" \
	  --stamp-skill "$(dir $(CLI_BIN))DozableKit_DozableKit.bundle/skills/doz/SKILL.md"
	@# deckhold-mac beside doz (install by rename: a running holder keeps its own file). Built only where the pinned
	@# toolchain is (make deckhold fills .tools/); without it doz builds as before and says so.
	@if [ -d "$${DECKHOLD_TOOLS:-.tools}/ghostty-src/.git" ]; then \
	  Guest/deckhold/build-mac.sh >/dev/null && cp .build/deckhold-mac/deckhold-mac "$(dir $(CLI_BIN)).deckhold-mac.new" \
	    && mv -f "$(dir $(CLI_BIN)).deckhold-mac.new" "$(dir $(CLI_BIN))deckhold-mac"; \
	else echo "note: deckhold-mac not built (no pinned toolchain in .tools — make deckhold once)"; fi
	@# dozchat-mac beside doz (a fenced session's `dozchat`), by rename. Needs only the Mac's cc.
	@Guest/dozchat/build-mac.sh >/dev/null && cp $(DOZCHAT_MAC) "$(dir $(CLI_BIN)).dozchat-mac.new" \
	  && mv -f "$(dir $(CLI_BIN)).dozchat-mac.new" "$(dir $(CLI_BIN))dozchat-mac" \
	  && ln -sf dozchat-mac "$(dir $(CLI_BIN))dozchat"
	@# ...and as `dozchat` beside it (a link), as an install puts it on the PATH: what a test runs as an agent would.

# The menu bar app (docs/engineering/menu-bar-app.md): the `Dozable` product assembled into .build/debug/Dozable.app —
# beside .build/debug/doz, where `doz app install` finds the copy it installs — and signed AD HOC, always (hardened
# runtime, the identifier, no entitlements): never the Developer ID from Makefile.config, which only `make release` uses.
# It is never opened here: `make test-cli-app` drives it through --dump-menu and --run-action only.
APP_BUNDLE := .build/debug/Dozable.app
app: ## Build the menu bar app, assemble .build/debug/Dozable.app, sign it ad hoc (never opened; doz app install --dest DIR installs it)
	swift build $(SWIFT_BUILD_SYSTEM) -j $(JOBS) --product Dozable
	Scripts/assemble-app.sh --exe .build/debug/Dozable --version "$$(cat VERSION)" --out .build/debug
	codesign --force --sign - --options runtime --identifier com.dozable.app $(APP_BUNDLE)
	codesign --verify --strict $(APP_BUNDLE)

# The DEV menu bar app (a contributor's tool, run beside the release one): Scripts/assemble-app.sh --dev.
DEV_APP_BUNDLE := .build/debug/Dozable Dev.app
app-dev: ## The DEV menu bar app: .build/debug/Dozable Dev.app (com.dozable.app.dev, a DEV badge; runs only ~/.local/doz-dev/bin/doz with its settings and store, registers nothing; DEV_DOZ= / DEV_CONFIG_HOME= / DEV_STORE= override), ad hoc, never opened
	swift build $(SWIFT_BUILD_SYSTEM) -j $(JOBS) --product Dozable
	Scripts/assemble-app.sh --dev --exe .build/debug/Dozable --version "$$(cat VERSION)" --out .build/debug \
	  --commit "$$(git rev-parse HEAD)" $(if $(DEV_DOZ),--dev-doz "$(DEV_DOZ)") $(if $(DEV_CONFIG_HOME),--dev-config-home "$(DEV_CONFIG_HOME)") \
	  $(if $(DEV_STORE),--dev-store "$(DEV_STORE)")
	codesign --force --sign - --options runtime --identifier com.dozable.app.dev "$(DEV_APP_BUNDLE)"
	codesign --verify --strict "$(DEV_APP_BUNDLE)"

install-cli: ## Build doz (release), sign it, install into PREFIX (default ~/.local): bin/doz → libexec/doz/ (+ the menu bar app's copy, libexec/doz/Dozable.app)
	swift build $(SWIFT_BUILD_SYSTEM) -j $(JOBS) -c release --product doz
	codesign --force --sign - --entitlements Scripts/doz.entitlements .build/release/doz
	mkdir -p "$(PREFIX)/bin" "$(PREFIX)/libexec/doz"
	rm -rf "$(PREFIX)/libexec/doz/DozableKit_DozableKit.bundle" "$(PREFIX)/libexec/doz/DozableKit_DozableWeb.bundle"
	cp -R .build/release/DozableKit_DozableKit.bundle "$(PREFIX)/libexec/doz/"
	cp -R .build/release/DozableKit_DozableWeb.bundle "$(PREFIX)/libexec/doz/"
	cp VERSION "$(PREFIX)/libexec/doz/VERSION"   # 602: the stamp `doz --version` reads (see `cli`)
	@# The manual (`doz docs`) beside it, and the skill's manual links stamped with this version (see `cli`).
	python3 Scripts/manual-bundle.py --out "$(PREFIX)/libexec/doz/manual" --version "$$(cat VERSION)" \
	  --stamp-skill "$(PREFIX)/libexec/doz/DozableKit_DozableKit.bundle/skills/doz/SKILL.md"
	@# NEVER overwrite the executable in place: a running `doz daemon` executes that very file, and
	@# rewriting it invalidates the running process's code signature — the Virtualization framework
	@# then refuses every VM it asks for ("Internal Virtualization error", 591). Copy + sign under a
	@# temporary name and RENAME over the old one: a running host keeps its original file (inode).
	cp .build/release/doz "$(PREFIX)/libexec/doz/.doz.new"
	codesign --force --sign - --entitlements Scripts/doz.entitlements "$(PREFIX)/libexec/doz/.doz.new"
	mv -f "$(PREFIX)/libexec/doz/.doz.new" "$(PREFIX)/libexec/doz/doz"
	@# deckhold-mac the same way — by rename (a running holder keeps its file), signed ad hoc, no entitlements.
	@if [ -d "$${DECKHOLD_TOOLS:-.tools}/ghostty-src/.git" ]; then \
	  Guest/deckhold/build-mac.sh >/dev/null && cp .build/deckhold-mac/deckhold-mac "$(PREFIX)/libexec/doz/.deckhold-mac.new" \
	    && codesign --force --sign - "$(PREFIX)/libexec/doz/.deckhold-mac.new" \
	    && mv -f "$(PREFIX)/libexec/doz/.deckhold-mac.new" "$(PREFIX)/libexec/doz/deckhold-mac"; \
	else echo "note: deckhold-mac not installed (no pinned toolchain in .tools — make deckhold once)"; fi
	@# dozchat-mac the same way — by rename (a running session keeps its file), signed ad hoc, no entitlements.
	Guest/dozchat/build-mac.sh >/dev/null && cp $(DOZCHAT_MAC) "$(PREFIX)/libexec/doz/.dozchat-mac.new" \
	  && codesign --force --sign - "$(PREFIX)/libexec/doz/.dozchat-mac.new" \
	  && mv -f "$(PREFIX)/libexec/doz/.dozchat-mac.new" "$(PREFIX)/libexec/doz/dozchat-mac"
	@# The menu bar app's copy beside doz (what `doz app install` installs), by rename too: assembled and signed as
	@# .Dozable.app.new, the old one moved aside, the new one renamed in, the old one removed.
	swift build $(SWIFT_BUILD_SYSTEM) -j $(JOBS) -c release --product Dozable
	rm -rf "$(PREFIX)/libexec/doz/.Dozable.app.new" "$(PREFIX)/libexec/doz/.Dozable.app.old"
	mkdir -p "$(PREFIX)/libexec/doz/.Dozable.app.new"
	Scripts/assemble-app.sh --exe .build/release/Dozable --version "$$(cat VERSION)" --out "$(PREFIX)/libexec/doz/.Dozable.app.new"
	codesign --force --sign - --options runtime --identifier com.dozable.app "$(PREFIX)/libexec/doz/.Dozable.app.new/Dozable.app"
	@if [ -e "$(PREFIX)/libexec/doz/Dozable.app" ]; then mv "$(PREFIX)/libexec/doz/Dozable.app" "$(PREFIX)/libexec/doz/.Dozable.app.old"; fi
	mv "$(PREFIX)/libexec/doz/.Dozable.app.new/Dozable.app" "$(PREFIX)/libexec/doz/Dozable.app"
	rm -rf "$(PREFIX)/libexec/doz/.Dozable.app.new" "$(PREFIX)/libexec/doz/.Dozable.app.old"
	ln -sf "$(PREFIX)/libexec/doz/doz" "$(PREFIX)/bin/doz"
	@# dozchat on the PATH beside doz: a Claude Code session run on this Mac without a fence answers in chat with it.
	ln -sf "$(PREFIX)/libexec/doz/dozchat-mac" "$(PREFIX)/bin/dozchat"
	@echo "installed $(PREFIX)/bin/doz — run: doz doctor"
	@"$(PREFIX)/libexec/doz/doz" daemon status 2>/dev/null | grep -q '^daemon .* running' \
	  && echo "note: a doz daemon is running the PREVIOUS build (it keeps working); \`doz daemon stop\` switches to this one — sandboxes hibernate and wake on it" || true

# ── The release (598) ────────────────────────────────────────────────────────
# `make release VERSION=X.Y.Z` builds release, packs the install layout above as
# dist/doz-X.Y.Z-macos-arm64.tar.gz (+ .sha256) — what the GitHub Release carries and Homebrew
# installs — signed with a Developer ID and notarised when Makefile.config says how (see
# Makefile.config.example), ad hoc otherwise. DRY_RUN=1 prints every command and runs none.
-include Makefile.config
SIGN_IDENTITY  ?=
NOTARY_PROFILE ?=
# 611: a real release is the PUBLIC flavor (no sound kernel, no Dozable's own ChatGPT sign-in); PUBLIC=0 for a private rc.
PUBLIC         ?= 1
# The official builds' closed package (anonymous usage statistics, the sign-up): a path or git URL (+ DOZ_CLOUD_REF),
# from Makefile.config. Passed to the RELEASE build only — never exported, so `make cli`, `make test` and CI never see it.
DOZ_CLOUD_PACKAGE ?=
DOZ_CLOUD_REF     ?=
DIST           ?= dist
# 675: cli (Homebrew, the tarball by hand) or helper (the build an app carries inside its bundle — docs/manual/33-*).
FLAVOUR        ?= cli
KERNEL_FILE    ?=

release: ## 598/611/675: build (PUBLIC=1 by default; PUBLIC=0 a private rc; FLAVOUR=helper the build an app carries) + strip (dSYM zip beside) + sign (+ notarise when configured) + pack dist/doz-VERSION-macos-arm64[-helper].tar.gz and its SHA-256, the pinned kernel inside (VERSION=X.Y.Z; KERNEL_CACHE= or KERNEL_FILE=; DRY_RUN=1 prints the plan)
	@VERSION="$(VERSION)" OUT="$(DIST)" JOBS="$(JOBS)" SWIFT_BUILD_SYSTEM="$(SWIFT_BUILD_SYSTEM)" FLAVOUR="$(FLAVOUR)" KERNEL_FILE="$(KERNEL_FILE)" \
	  SIGN_IDENTITY="$(SIGN_IDENTITY)" NOTARY_PROFILE="$(NOTARY_PROFILE)" HARDENED="$(HARDENED)" \
	  PUBLIC="$(PUBLIC)" TEST_BUILD="$(TEST_BUILD)" SOUND_KERNEL="$(SOUND_KERNEL)" NO_SOUND_KERNEL="$(NO_SOUND_KERNEL)" \
	  DRY_RUN="$(DRY_RUN)" SKIP_BUILD="$(SKIP_BUILD)" DOZ_CLOUD_PACKAGE="$(DOZ_CLOUD_PACKAGE)" DOZ_CLOUD_REF="$(DOZ_CLOUD_REF)" \
	  Scripts/release.sh

# ── Updates: the signed feed and the Homebrew channels (611) ─────────────────
# The feed is https://updates.dozable.com/v1/feed.json (Distribution in Sources/DozableHost/Updates.swift — the
# ONE place the feed, tap and repository names live). UPDATES_DIR / TAP_DIR are local checkouts of the Pages repo
# and the tap (Makefile.config); they default to scratch folders until those repositories exist. Nothing is pushed
# unless PUSH=1, and the GitHub release is printed, never created.
UPDATES_DIR ?= $(or $(TMPDIR),/tmp/)doz-updates-site
TAP_DIR     ?= $(or $(TMPDIR),/tmp/)doz-homebrew-tap
WEBSITE_DIR ?= $(or $(TMPDIR),/tmp/)doz-website
CHANNEL     ?= canary

doz-update-keys: ## 611: ONCE, by the owner — make Dozable's update-signing key in the login keychain (asks first) and print its public key to commit
	@swift Scripts/update-key.swift generate

publish: ## 611: put dist/doz-VERSION's tarball on the feed + the channel formulas (VERSION=, NOTES=notes.md, CHANNEL=canary|beta|stable; DRY_RUN=1; PUSH=1)
	@VERSION="$(VERSION)" NOTES="$(NOTES)" CHANNEL="$(CHANNEL)" DIST="$(DIST)" UPDATES_DIR="$(UPDATES_DIR)" TAP_DIR="$(TAP_DIR)" \
	  DRY_RUN="$(DRY_RUN)" PUSH="$(PUSH)" Scripts/publish.sh

publish-docs: ## 770: this version's manual on the website at /v/VERSION/ — built from the tag (VERSION=, CHANNEL=canary|beta|stable; DRY_RUN=1; PUSH=1)
	@VERSION="$(VERSION)" CHANNEL="$(CHANNEL)" WEBSITE_DIR="$(WEBSITE_DIR)" DRY_RUN="$(DRY_RUN)" PUSH="$(PUSH)" Scripts/publish-docs.sh

promote: ## 611: move a published build to a wider channel — never rebuilds (BUILD=N or VERSION=X.Y.Z, CHANNEL=beta|stable; PUSH=1)
	@BUILD="$(BUILD)" VERSION="$(VERSION)" CHANNEL="$(CHANNEL)" UPDATES_DIR="$(UPDATES_DIR)" TAP_DIR="$(TAP_DIR)" PUSH="$(PUSH)" Scripts/promote.sh

test-updates: cli ## 611: the update pipeline end to end with a TEST key (no network): release-shaped tarballs → publish → promote → a local feed server → doz update --check/notify/auto (tarball swap, a fake brew, channels, a downgrade refused, a tampered entry)
	@Scripts/test-updates.sh "$(CLI_BIN)"

# The recipe catalogue (Sources/DozableKit/RecipeCatalogue.swift): the tree's recipe data, signed with the update key,
# in DIRECTORY_DIR — a checkout of the recipe directory's own Pages repository (doz.sh): v1/recipes.json +
# v1/recipes/<serial>/, v1/index.json, CNAME, .nojekyll. Never the update site. This build's doz must use it before
# anything is written; nothing is pushed without PUSH=1. MIN_DOZ= the oldest doz that reads every file. A community
# catalogue (COMMUNITY=1) goes to UPDATES_DIR, your own site's folder.
DIRECTORY_DIR ?= $(or $(TMPDIR),/tmp/)doz-directory-site

publish-recipes: cli ## The tree's recipe data as a signed recipe catalogue in DIRECTORY_DIR (the doz.sh site: catalogue, index.json, CNAME) (MIN_DOZ=, DRY_RUN=1; PUSH=1 pushes — the owner's word first). COMMUNITY=1 RECIPES_DIR=<your YAML> UPDATE_KEY_FILE=<your key> UPDATES_DIR=<your site>: a community catalogue, signed with its publisher's own key
	@DIRECTORY_DIR="$(DIRECTORY_DIR)" UPDATES_DIR="$(UPDATES_DIR)" MIN_DOZ="$(MIN_DOZ)" DRY_RUN="$(DRY_RUN)" PUSH="$(PUSH)" COMMUNITY="$(COMMUNITY)" DOZ="$(CLI_BIN)" Scripts/publish-recipes.sh

test-recipe-catalogue: cli ## The recipe catalogue end to end with a TEST key (no network): publish an edited tree → a local server → a real daemon's refresh (404, then a catalogue) → a new host start applies it → new processes use it; a tampered file never used; idempotent; nothing pushed
	@Scripts/test-recipe-catalogue.sh "$(CLI_BIN)"

test-community-recipes: cli ## 653: your own recipes and community catalogues end to end, offline, a THROWAWAY key: doz recipe new fails the check then passes once filled in; the label in doz search and doz try's list; Dozable's id refused; a catalogue refused before its key is confirmed, used after; a clashing source refused whole; a tampered serial refused; removal keeps a sandbox's record; nothing pushed
	@Scripts/test-community-recipes.sh "$(CLI_BIN)"

test-cli-startup: cli ## The cost of a start: ls/sessions/exec/attach build no recipe part (DOZ_TEST_STARTUP_TRACE); median doz ls --json <= STARTUP_MAX_MS (60), <= 1 s under taskpolicy -b; doctor's priority warning, a host started from the background leaves it; then the cost of a ping (test-cli-ping) (scratch stores, no VM)
	python3 Scripts/startup-check.py $(CLI_BIN)
	python3 Scripts/ping-check.py $(CLI_BIN)

test-cli-ping: cli ## What a ping costs: a scratch store with 60 session records (45 from an older login, through the login seams and a FAKE launchctl) and up to 5 harmless holders — daemon status --json median <= 100 ms, its own time <= 50 ms, no login look; sessions ls @mac without -q <= 150 ms and within 50 ms of -q; 15 at once, the slowest <= 400 ms (PING_CHECK_ENFORCE=0 reports, PING_CHECK_REPORT=PATH writes the numbers)
	python3 Scripts/ping-check.py $(CLI_BIN)

test-cli-keychainlocked: cli ## A daemon started where the login keychain is locked (the guarded DOZ_TEST_KEYCHAIN_LOCKED seam): said before it starts, named as the reason by account ls and doctor; a normal one says nothing; it never runs the login keep-alive (a FAKE claude) (scratch store, no VM)
	python3 Scripts/keychain-locked-check.py $(CLI_BIN)

test-cli-exectimeout: cli vmtest-host ## exec --timeout: counted from doz's start, 124 from the daemon at the deadline — a running command killed, a cold start and a wake that outlast it go on, a stopped client still ends 124 (a lab sandbox, scratch store)
	perl -e 'alarm shift; exec @ARGV' 900 $(VMTEST_BIN) cli-exectimeout --doz $(CLI_BIN)

test-cli: cli vmtest-host ## 585 CLI suite: the signed doz from separate processes (up/exec/run/attach, lifecycle, points, two sandboxes, kill -9 host, idle exit); 594: onboarding, init/up, the agent prompt, uninstall (stores /tmp/dzo-PID-*)
	perl -e 'alarm shift; exec @ARGV' 10800 $(VMTEST_BIN) cli --doz $(CLI_BIN) --store "$(CLITEST_STORE)"

test-cli-onboarding: cli vmtest-host ## 594: only test-cli's onboarding part (onboard, a joining start, detach/cancel, init/up, the agent prompt in pi + claude-code, uninstall)
	perl -e 'alarm shift; exec @ARGV' 3000 $(VMTEST_BIN) cli-onboarding --doz $(CLI_BIN)

test-cli-terminal: cli vmtest-host ## 594 W13: only test-cli's terminal part — on a pty, a detach / a session's end / SIGHUP put the outer terminal's modes and termios back
	perl -e 'alarm shift; exec @ARGV' 900 $(VMTEST_BIN) cli-terminal --doz $(CLI_BIN)

test-cli-alwayson: cli vmtest-host ## The always-on daemon (also in test-cli), no VM: default settings keep it running with nothing open; daemon.always_on off applies at once (it exits when idle); its program replaced by rename while nothing runs → it restarts in place, one daemon, no command typed; the dashboard follows a Homebrew-shaped upgrade (restarts itself with no page open; doz ui restart runs the keg installed now); the dashboard published on Tailscale through a FAKE tailscale in a scratch Homebrew prefix, the fake launchctl and a scratch LaunchAgents folder (publish, doctor, again, status, unpublish --logout, a sign-in never approved) (scratch store)
	perl -e 'alarm shift; exec @ARGV' 900 $(VMTEST_BIN) cli-alwayson --doz $(CLI_BIN)

test-cli-chat: cli vmtest-host ## The chat server run by the daemon, no VM: a scratch store and free ports — on/off/status, add (the token in no log, file, --json or ps), a room, a message each way through the owner's socket and an agent's token, TCP never you, a killed server restarted, a port in use, off keeps the data, tokens replaced and removed, no server left after daemon stop or kill -9, chat keeps an idle daemon up, and it follows a program replaced by rename; doz chat import of a copy made for import (refused with secrets or while on, nobody woken, history kept aside)
	perl -e 'alarm shift; exec @ARGV' 600 $(VMTEST_BIN) cli-chat --doz $(CLI_BIN)

test-cli-workspace: cli vmtest-host ## Workspaces, no VM: a scratch store, free ports, a lab sandbox never booted and a harmless session on this Mac — ls with no daemon starts none, loose agents, new makes the room (nothing posted), an existing room refused or linked, adopt/release (doz.json and sessions.json unchanged, workspace in --json), show/log with the daemon stopped, an unknown field kept, modes, rename, the doz rename/rm hooks, chat off, no folders; the manager (a FAKE claude, a scratch fence home): recorded not started, the set-up check's gaps, start (the invite, your brief first, then "is up"), the leak sweep, one live workspace per bot, stop and start again (the brief never twice), unfenced only when named (its 0600 token file gone at stop), a VM manager's gap, the refusals, ls/show with the daemon stopped; workers: refused while setting up, worker add (an anonymous bot1, fenced: the invite, then "is up"), the leak sweep, worker ls, unfenced only when named (its token file gone at end, the token then 401), a bot as a worker and one live workspace both ways, end (kept, out of chat, the name free again), the refusals, worker ls with the daemon stopped; the brief: an edit while setting up posts nothing, after the start announced once as you (--if-brief another sha256 refused), chat read --with-log; a running session filed into a workspace that is setting up marks it started with nothing posted, and released it runs on; the dry run (nothing written, no daemon, the gaps; a refusal exits as new), its printed commands make the same workspace in a fresh store, --worker-isolation, --network, --new-folder recorded, --worker-isolation unfenced refused, --start posts the kick-off once; worker add --dry-run (the plan and the command exactly, nothing changed; a refusal exits as the add; with the daemon stopped none starts); the lifecycle (a scratch Bin, scratch Claude folders): sleep --dry-run writes nothing, sleep ends every session keeping its record and launch secret, wake resumes the same conversations, an unfenced worker's token file gone while asleep and back 0600 in 0700, a program with no conversation starts fresh, finish asks (exit 5 with no terminal) and keeps the room writable, reopen then wake, archive (the typed name; the room read-only, an anonymous worker's token 401, a bot's held), restore, delete (refused while running; the record gone, the folder untouched, adopted agents loose, the room archived and readable), --bin-folders into the test's Bin and the store and your home refused, --if-plan with an old plan, chat off, every --dry-run with the daemon stopped; the wide views: a fenced session's launch secret by name, destination and fingerprint in show --network --json and its sentinel value nowhere (answers, logs, the store, ps), show --folders lists a file touched after the start and not one before nor a link's target, log --limit/--before pages, show --can-do and --network with the daemon stopped start none; --request-id (the stub agent): new and worker add replayed with the first answer (one reviewer), the same id with other arguments refused (3, request-id-reused, naming the flag, never its value), kept across a daemon restart, per command
	perl -e 'alarm shift; exec @ARGV' 2400 $(VMTEST_BIN) cli-workspace --doz $(CLI_BIN)

test-cli-group: cli vmtest-host ## Workspace groups, one level on this Mac, no VM, nothing started: a scratch store, free ports, the memory keychain — the group studio (engine managed by isodiag, town and switch with no manager, gm the group manager): Fenced with no superadmin in words, one group per workspace, the seats in each main room and the group room, who watches each member, --as G/MANAGER's reads and refusals, a notice in a member's room, a group grant and a workspace grant overriding it, superadmin never by an agent's token, remove leaves the member byte-identical, a group service from the group's or a member's folder only, a group schedule to its manager only, ls/show with the daemon stopped, rm (GR1–GR11)
	CLI_WORKSPACE_ROWS=group perl -e 'alarm shift; exec @ARGV' 900 $(VMTEST_BIN) cli-workspace --doz $(CLI_BIN)

test-cli-workspace-vm: cli vmtest-host ## A workspace's manager and workers in micro VMs: scratch lab VMs, one running at a time (the seams DOZ_TEST_MANAGER_IMAGE / DOZ_TEST_WORKER_IMAGE=lab and DOZ_TEST_MANAGER_ARGV / DOZ_TEST_WORKER_ARGV — FAKE scripts, never Claude Code), free ports, the memory keychain: the invite, your brief, then "is up"; only the placeholder in the guest; stop keeps the disk; a restart posts nothing; a VM worker of its own, a second one sharing its sandbox as its own participant (its own variables, aliased), end keeps the other talking, end stops and keeps the sandbox, --rm deletes it; the lifecycle: sleep hibernates a shared sandbox once (the same pids after the wake), finish then reopen and wake cold-boot it (both up again), archive --remove-sandboxes keeps a template first, delete --remove-sandboxes removes only what Dozable made (an adopted sandbox stays loose)
	perl -e 'alarm shift; exec @ARGV' 2400 $(VMTEST_BIN) cli-workspace-vm --doz $(CLI_BIN)

test-cli-bots: cli vmtest-host ## Agents (doz agent; doz bot, its alias, row by row), no VM: a scratch store, free ports, the memory keychain — ls with no daemon starts none; new (fenced, inbox) listed by bot ls and chat who as a bot; no token in any file, log, --json or ps; show with the daemon stopped; refusals; a bot elsewhere's token shown once in a 0600 file, rotated, retired (401, its messages keep its name, the name refused); adopt replaces the token (--yes); the chat guards; set keeps the token and an unknown field
	perl -e 'alarm shift; exec @ARGV' 600 $(VMTEST_BIN) cli-bots --doz $(CLI_BIN)

test-cli-timeline: cli vmtest-host ## This Mac's history, no VM: a scratch store — the catalogue with no daemon (this Mac, starts none); an action, a workspace line and a grant with the contract's ids; a restart keeps them and closes the earlier daemon run; the live feed; retention settings, a clock moved ahead (DOZ_TEST_TIMELINE_NOW), prune --dry-run then a real prune: only the history's and the four new tables' old rows go, old sentinel metrics rows and the grants log remain, doz workspace log answers; rebuild gives the same ids; the file deleted is made again; the daemon stopped answers in-process and starts none; no real host name or path
	perl -e 'alarm shift; exec @ARGV' 600 $(VMTEST_BIN) cli-timeline --doz $(CLI_BIN)

test-cli-timeline-vm: cli vmtest-host ## The history with one scratch lab VM: a denied connection's host only as a sensitive attr (no host, path or query in an answer), a fake key's placeholder refused over plain HTTP as key.use, samples after two intervals each under 2 ms
	perl -e 'alarm shift; exec @ARGV' 1200 $(VMTEST_BIN) cli-timeline-vm --doz $(CLI_BIN)

test-cli-macs: cli vmtest-host ## Your Macs (doz ui macs), no VM, no other Mac: two scratch stores, the second running a doz ui named mini on a port the system chose, and a local page that is not Dozable — ls with nothing starts no daemon; add mini answers (reportedName mini); add router is not-dozable; a sign-in link, a query, a path, a login, a bad or taken name, a taken address and this Mac's own dashboard refused without being repeated, macs.json unchanged; mini stopped → refused or timeout, lastSeenAt kept; --no-check never checked; macs.json 0600 with no cap=, code= or token shape; rm; ls with the daemon stopped starts none, and the daemon's macs-ls answers the same
	perl -e 'alarm shift; exec @ARGV' 300 $(VMTEST_BIN) cli-macs --doz $(CLI_BIN)

test-cli-skill: cli vmtest-host ## The agent briefing, no VM, no daemon: doz --help names doz workspace new within its first 25 lines; doz skill show doz --json → {kind: Skill, schema: 1, name, path} in the bundle beside the signed doz, the text exactly that file, an unknown skill 2 not-found naming doz; an installed layout (bin/doz → libexec/doz/doz) finds its own bundle's copy
	perl -e 'alarm shift; exec @ARGV' 300 $(VMTEST_BIN) cli-skill --doz $(CLI_BIN)

test-cli-daemon: cli vmtest-host ## The daemon's login item (also in test-cli), no VM, a scratch LaunchAgents folder and a FAKE launchctl (Scripts/fake-launchctl.py — never the real ones): ask writes nothing; on → one plist (stable doz, no KeepAlive) + bootstrap; the job starts a daemon with parent 1 and exits; held by daemon stop; a locked daemon replaced; a locked client kickstarts; a locked restart refused; the stable path after a keg upgrade; always_on off removes it; nuke/uninstall remove only this label; the menu bar app's job wins
	perl -e 'alarm shift; exec @ARGV' 600 $(VMTEST_BIN) cli-daemon --doz $(CLI_BIN)

test-cli-app: cli app app-dev vmtest-host ## The menu bar app with no screen (no VM): --dump-menu with no doz, a fresh store (nothing registered); --run-action start → a daemon with parent 1 that outlives the app's process group; stop → held; a FAKE old doz → what still works; the dashboard through the browser seam (one open line, no link anywhere); the dashboard watches the app it was started for (--for-app a stand-in: killed → it stops once no page is open; Open in Browser too; a relaunch adopts; one started by hand never stopped); doz replaced by rename → the next dump; doz app install|status|uninstall --dest a scratch folder (verified, quarantine gone, swapped by rename, a tampered copy refused) and doz uninstall removing it
	perl -e 'alarm shift; exec @ARGV' 900 $(VMTEST_BIN) cli-app --doz $(CLI_BIN) --app $(APP_BUNDLE) --dev-app "$(DEV_APP_BUNDLE)"

test-cli-hoststop: cli vmtest-host ## 594 W22: only test-cli's daemon-stop part (the target keeps its name) — doz host unknown, each sandbox's line (plain off a terminal, animated on a pty), --json, nothing running, a daemon killed mid-stop
	perl -e 'alarm shift; exec @ARGV' 900 $(VMTEST_BIN) cli-hoststop --doz $(CLI_BIN)

test-cli-agentsudo: cli vmtest-host ## 594 W23: only test-cli's agent-sudo part — sudo apt-get install in a fresh claude-code sandbox, --no-agent-sudo, the setting at the next boot, root reaches no more (prepares claude-code; network)
	perl -e 'alarm shift; exec @ARGV' 2400 $(VMTEST_BIN) cli-agentsudo --doz $(CLI_BIN)

test-cli-points: cli vmtest-host ## 594 W25–W27: restore point names never cut + lookup by name/id/prefix, check before asking (W26), exec/run start an off sandbox
	perl -e 'alarm shift; exec @ARGV' 900 $(VMTEST_BIN) cli-points --doz $(CLI_BIN)

test-vm-status: cli vmtest-host ## 612: what the agent is doing (OSC 7501) — a FAKE agent in a lab asks, deckhold answers, it reports working → blocked → done → working → error: the daemon's status per step (sessions, ls, events, doz ls/sessions), no viewer and a viewer (the bytes unchanged), sleep and hibernate with their wakes, the exit, host.log without the program's text, shutdown (scratch store)
	perl -e 'alarm shift; exec @ARGV' 1500 $(VMTEST_BIN) cli-status --doz $(CLI_BIN)

test-cli-grids: cli vmtest-host ## 648: painted thumbnails — a session prints coloured text; session-grids (over the daemon's status watcher) returns its grid with those colours; the same gen answers unchanged, new output a new grid; asleep it answers not-running and stays asleep, its saved screen carries the grid; no host: no answer, none started (scratch store)
	perl -e 'alarm shift; exec @ARGV' 1200 $(VMTEST_BIN) cli-grids --doz $(CLI_BIN)

test-cli-sessions: cli vmtest-host ## 608: a program in /workspace keeps its folder across hibernate and a daemon restart; doz sessions restart|end (SIGHUP ignored → TERM, tmux, a missing session, never a wake, a racing open, the record), folder.view off and on; doz sessions send (acknowledged, into a hibernated sandbox 5 of 5, --then-screen) and screen (live, saved when asleep, --wake)
	perl -e 'alarm shift; exec @ARGV' 1500 $(VMTEST_BIN) cli-sessions --doz $(CLI_BIN)
	perl -e 'alarm shift; exec @ARGV' 1200 $(VMTEST_BIN) cli-sessionsend --doz $(CLI_BIN)

test-cli-host: cli vmtest-host ## Sessions on this Mac (@mac), no VM: the real deckhold-mac, a scratch store and folder, harmless programs only (sh, a fake agent) — refusals, the clean environment, the socket folder, OSC 7501 status, send/screen, a host stop and kill -9 adopted (same pid), end/restart, gone, bypass marked
	perl -e 'alarm shift; exec @ARGV' 900 $(VMTEST_BIN) cli-host --doz $(CLI_BIN)

test-cli-ref: cli vmtest-host ## A session's reference alone (test-cli-host's CR1–CR6, no VM): doz sessions ref for each kind with no daemon started, --copy to the test's clipboard file or OSC 52 over ssh, Ctrl-] y and a click on the frame's session name in a pty attach, the live folder after a cd, and no secret, environment value or argv in any of it
	CLI_HOST_ONLY=ref perl -e 'alarm shift; exec @ARGV' 900 $(VMTEST_BIN) cli-host --doz $(CLI_BIN)

test-cli-agentfrom: cli vmtest-host ## 791n: doz agent new NAME --from claude:ID end to end against a FAKE Claude (no VM): the plan, the refusals, the move (a hang-up, the same conversation, argv and environment), kept, an agent moving itself, a failed start, binding an agent
	CLI_HOST_ONLY=agentfrom perl -e 'alarm shift; exec @ARGV' 900 $(VMTEST_BIN) cli-host --doz $(CLI_BIN)

test-cli-attention: cli vmtest-host ## What the agent needs from you, alone (make test-cli-host's AT1–AT9): a FAKE agent's OSC 7501 reports, the daemon's debounce, a look (an attach, a key, a focus-in; never a send), the frame's words and blink on a pty, the title/bell/OSC 9, the done message private
	CLI_HOST_ONLY=attention perl -e 'alarm shift; exec @ARGV' 900 $(VMTEST_BIN) cli-host --doz $(CLI_BIN)

test-cli-outdated: cli vmtest-host ## Sessions on an older doz, alone (make test-cli-host's OD1–OD11): holders started under a daemon stamped as another build, a re-signed holder, a nulled version — the words in ls and --json, the frame's ↻ on a pty, the menu's line, the single restart, the bulk restart's dry run, skips and run (FAKE claude, sh, the fake OSC agent)
	CLI_HOST_ONLY=outdated perl -e 'alarm shift; exec @ARGV' 900 $(VMTEST_BIN) cli-host --doz $(CLI_BIN)

test-cli-suspend: cli vmtest-host ## Ctrl-Z in a held session, alone (make test-cli-host's SZ1–SZ6): FAKE programs only — one that suspends itself continued (back, the notice, the same pid, never stopped), a held shell's job control untouched, an undo-on-Ctrl-Z one never continued, a SIGSTOPped one not continued but Ctrl-] z and doz sessions fg do it, a fenced session stopped for git stays stopped (fg names resume), sessions send with nobody attached
	CLI_HOST_ONLY=suspend perl -e 'alarm shift; exec @ARGV' 900 $(VMTEST_BIN) cli-host --doz $(CLI_BIN)

test-cli-fence: cli vmtest-host ## Fenced sessions on this Mac (@mac --fenced), no VM: the real deckhold-mac, a scratch store, folder and HOME with twins of your secrets, harmless programs only — writes and reads held to the folder, temp and caches the session's own, git hooks/config guarded (stop, strip, quarantine, resume, a detached re-adder), the store/sockets/Keychain/network closed, restart re-seeds, adoption, start cost
	perl -e 'alarm shift; exec @ARGV' 900 $(VMTEST_BIN) cli-fence --doz $(CLI_BIN)

test-cli-sessionsend: cli vmtest-host ## doz sessions send / screen alone (a lab sandbox, scratch store)
	perl -e 'alarm shift; exec @ARGV' 1200 $(VMTEST_BIN) cli-sessionsend --doz $(CLI_BIN)

test-cli-timezone: cli vmtest-host ## 594 W10: the sandbox follows the Mac's (stubbed) time zone at boot and every wake, or sandbox.timezone
	perl -e 'alarm shift; exec @ARGV' 900 $(VMTEST_BIN) cli-timezone --doz $(CLI_BIN)

test-cli-images: cli vmtest-host ## 594 W28–W30: an older doz's pi image said (image ls, doctor, create, ls), never rebuilt by itself (a newer release neither); --rebuild; reset; own hostname; /usr/games (network)
	perl -e 'alarm shift; exec @ARGV' 3000 $(VMTEST_BIN) cli-images --doz $(CLI_BIN)

BASES_PARTS ?= cli,dockerfile,real,matrix
test-cli-bases: cli vmtest-host ## 596: base × agent images — doz base ls, --agent/--base/--dockerfile, doz_project.yaml; Dockerfiles through a FAKE container (install recorded, services, build/import/bake, unchanged = no bake, rebuild available, reset); the REAL container build (needs Apple's services — SKIPs otherwise; BASES_START_BUILDER=1 starts them through doz); the matrix Node/Python/Go/Debian/Alpine × Claude Code/none + pi on Python (network, ~1 h). BASES_PARTS=… picks
	BASES_PARTS="$(BASES_PARTS)" perl -e 'alarm shift; exec @ARGV' 7200 $(VMTEST_BIN) cli-bases --doz $(CLI_BIN)

test-cli-permissions: cli vmtest-host ## 597: agent permissions — doz net permissions / NAME / allow / deny, create --allow, Claude Code's own hosts reached under Standard, a refusal → a suggestion, live changes, the web warns, the facts in plain words, stored by name, defaults.permissions (prepares claude-code; network)
	perl -e 'alarm shift; exec @ARGV' 2400 $(VMTEST_BIN) cli-permissions --doz $(CLI_BIN)

test-cli-clipboard: cli vmtest-host ## 599 (594.B1): OSC 52 → the Mac clipboard (a file, DOZ_TEST_PASTEBOARD) with a notice each time; a read never answered; 1 MiB + rate limits; sandbox.clipboard off (per sandbox, for all)
	perl -e 'alarm shift; exec @ARGV' 900 $(VMTEST_BIN) cli-clipboard --doz $(CLI_BIN)

test-cli-ports: cli vmtest-host ## 617 (RP-1): web ports in a real VM — doz ports add/ls/rm, doz open (the opener seam), the Mac's 127.0.0.1 only, a taken Mac port moved and kept, closed on sleep/hibernate/daemon stop/shutdown and back on wake/start
	perl -e 'alarm shift; exec @ARGV' 900 $(VMTEST_BIN) cli-ports --doz $(CLI_BIN)

test-cli-browser: cli vmtest-host ## 599 (594.B2): xdg-open/$BROWSER → the Mac's browser (a file, DOZ_TEST_OPEN_URL), a fake OAuth sign-in's localhost callback forwarded into the sandbox; refusals, rate, sandbox.browser_bridge off
	perl -e 'alarm shift; exec @ARGV' 900 $(VMTEST_BIN) cli-browser --doz $(CLI_BIN)

test-cli-openfiles: cli vmtest-host ## 599b: xdg-open/open/doz-open FILE in a shared-workspace sandbox → the Mac file in its default app or a listed one (a file, DOZ_TEST_OPEN_URL — never a real app); every refusal (outside, .., links out, non-documents, Mach-O as .txt, unlisted app, off, isolated), rate, URLs as before
	perl -e 'alarm shift; exec @ARGV' 900 $(VMTEST_BIN) cli-openfiles --doz $(CLI_BIN)

test-cli-files: cli vmtest-host ## 643: doz files — a shared workspace listed and watched ON THE MAC (off: no host; the rules as the guest sees them; a link out refused; --watch: one batch for a Mac and a guest change, nothing hidden, no host started, a sleeping sandbox stays asleep); an isolated one listed from inside while it runs, refused asleep, never watched
	perl -e 'alarm shift; exec @ARGV' 1200 $(VMTEST_BIN) cli-files --doz $(CLI_BIN)

test-cli-github: cli vmtest-host ## 599d: GitHub as the user through SEAMS only — a fake GitHub (git http-backend over TLS, its own CA; the proxy's upstream seam), a fake gh, a throwaway ssh-agent: clone, the swap (Basic + token), read-only refusals (push, API, GraphQL mutation), no token in the guest, push, identity, key source, off revokes, SSH agent on/off (prepares claude-code)
	perl -e 'alarm shift; exec @ARGV' 2400 $(VMTEST_BIN) cli-github --doz $(CLI_BIN)

AGENTS ?= claude-code pi codex gemini grok
profile-agents: cli ## 617: the network profile of each agent (AGENTS="grok gemini"): a fresh try with the Open network in a scratch store (PROFILE_WORK, default /tmp/doz-profile), every HTTPS request decrypted and logged, its first start + a short scripted task (fake keys; xAI/Google through a fake provider) → profiles/AGENT.json, keeping every determination already made. DIFF=1: report new / missing endpoints only (exit 1 on a new one) — never writes, never allows
	Scripts/profile-agents.sh $(if $(DIFF),--diff,) $(AGENTS)

test-cli-agents: cli vmtest-host ## 617: the recipe agents (Grok Build, Gemini CLI, Antigravity CLI) in real VMs through SEAMS only — a fake provider over TLS (Scripts/fake-provider.py), fake keys in memory, a fake op: the pin, the launcher, the swap, no key in the guest, the leak guard, a fresh try with no counted refusal, op as a key source (AGENTS_PARTS=grok,gemini,antigravity; AGENTS_KEEP=1 keeps the store; network: the registries + Google's release)
	perl -e 'alarm shift; exec @ARGV' 5400 $(VMTEST_BIN) cli-agents --doz $(CLI_BIN)

# 617: every recipe run for real — build, verify, a fresh try with fake keys against a stand-in provider, its `check`
# turn, no key in the guest, the leak guard, and its OSC 7501 states (Scripts/recipe-check.py; docs/recipes/RECIPE-FORMAT.md).
RECIPE_STORE ?= /tmp/doz-recipe-check
recipe-check: cli ## 617: run each recipe for real (RECIPES="grok gemini" or all) in a scratch store (RECIPE_STORE, default /tmp/doz-recipe-check; images kept, sandboxes never): build at the pin, verify, a fresh try with FAKE keys against Scripts/fake-provider.py, the recipe's check turn, the key swapped in and never in the guest, the leak guard, and for status osc7501 idle/working/done seen; a JSON report (RECIPE_REPORT, default $(RECIPE_STORE)/report.json; RECIPE_SUMMARY appends a markdown table; RECIPE_VERSIONS=latest; a recipe that can use several providers/gateways is checked with each, RECIPE_SELECTIONS=default for its default only); every agent whose default session is the agent: its first screen, nothing typed — no setup wizard, sign-in, consent or trust question (RECIPE_ONLY=screen: that check alone). Exits non-zero on any failure
	@test -n "$(RECIPES)" || { echo 'name the recipes: make recipe-check RECIPES="grok gemini" (or RECIPES=all)' >&2; exit 64; }
	/usr/bin/python3 Scripts/recipe-check.py --store "$(RECIPE_STORE)" $(if $(RECIPE_REPORT),--report "$(RECIPE_REPORT)",) $(if $(RECIPE_SUMMARY),--summary "$(RECIPE_SUMMARY)",) $(if $(RECIPE_VERSIONS),--versions $(RECIPE_VERSIONS),) $(if $(RECIPE_SELECTIONS),--selections "$(RECIPE_SELECTIONS)",) $(if $(RECIPE_ONLY),--only $(RECIPE_ONLY),) $(RECIPES)

agent-currency: ## 617: every agent's latest release, its date and age, freshness, deprecation, its GitHub repository archived or not, and its recorded lifecycle → profiles/currency.json; TODO lines for a new release (re-profile its network) or a deprecation/archive (review its lifecycle). Read-only requests to npm, the vendor manifest and GitHub
	Scripts/agent-currency.py

# 655: the recipe ingredient audit (Scripts/recipe_audit.py; docs/recipes/RECIPE-FORMAT.md "Checking a recipe"). Read-only,
# no key, no VM. The Recipes workflow runs it nightly after agent-currency (its `latest` rows are currency's data).
recipe-audit: ## 655: every published recipe's ingredients (RECIPES="a b": any) against the public registries — pin still there with its integrity, install.extras bytes, pypi lock hashes, behind the latest (currency's data), plus the base images' digests, the Node/Python runtimes and Claude Code's native build; each ok|changed|behind|gone|unchecked → profiles/audit.json (the published set only) + a table (RECIPE_AUDIT_REPORT also writes the JSON there, RECIPE_AUDIT_SUMMARY appends the Markdown, RECIPE_AUDIT_CACHE = the download-hash cache). Exits 1 on changed or gone. PROPOSE=1: rewrites each behind non-built-in recipe's YAML pin (verified against a download) and runs make recipes — never commits; then make recipe-check RECIPES=…
	/usr/bin/python3 Scripts/recipe_audit.py $(if $(RECIPES),--recipes "$(RECIPES)",) $(if $(PROPOSE),--propose,) $(if $(RECIPE_AUDIT_CACHE),--cache "$(RECIPE_AUDIT_CACHE)",) $(if $(RECIPE_AUDIT_REPORT),--report "$(RECIPE_AUDIT_REPORT)",) $(if $(RECIPE_AUDIT_SUMMARY),--summary "$(RECIPE_AUDIT_SUMMARY)",)

test-recipe-audit: ## 655: the recipe audit's decisions on fixtures, the network refused (also run by make test: RecipeAuditScriptTests)
	/usr/bin/python3 -I -W error::ResourceWarning Tests/Scripts/test_recipe_audit.py

test-cli-try: cli vmtest-host ## 617: doz try on a terminal (script(1)) through seams only — the key card with a FAKE key typed hidden (never in accounts.json), the try made and attached, Ctrl-] twice and "Keep this try?": Enter sleeps it, an unknown answer is asked again, d deletes it and its empty folder, k keeps it; --rm and --keep ask nothing; the slept try wakes (prepares grok at its pin)
	perl -e 'alarm shift; exec @ARGV' 2400 $(VMTEST_BIN) cli-try --doz $(CLI_BIN)

test-cli-codex: cli vmtest-host ## 599i: Codex through SEAMS only — a fake OpenAI over TLS (its own CA; the proxy's, the sign-in's and the refresh's upstream), the browser seam: Dozable's own ChatGPT sign-in, the real Codex in a VM answered via chatgpt.com with the placeholder swapped, a renewal on the Mac, the guest's renewal answered by the proxy, no token in the guest, no silent fallback, an API key, Alpine (prepares codex + alpine-codex; network: Docker Hub + npm; CODEX_KEEP=1 keeps the store)
	perl -e 'alarm shift; exec @ARGV' 5400 $(VMTEST_BIN) cli-codex --doz $(CLI_BIN)

test-cli-projectwizard: cli vmtest-host ## 599f: doz init --yes (every choice a flag) then doz up in the folder makes exactly that sandbox; doz_project.yml; both spellings refused; an interactive doz init on a pseudo-terminal walks the 9 steps, and again replaces the file only after its diff and a yes
	perl -e 'alarm shift; exec @ARGV' 1200 $(VMTEST_BIN) cli-projectwizard --doz $(CLI_BIN)

tools-fixture: ## 599h: download gh's pinned linux-arm64 release ONCE into the vmtest store's fixtures (test-cli-tools serves it from a local server — tests never reach github.com)
	@mkdir -p "$(VMTEST_STORE)/fixtures"
	@f="$(VMTEST_STORE)/fixtures/gh_2.102.0_linux_arm64.tar.gz"; \
	if [ "$$(shasum -a 256 "$$f" 2>/dev/null | cut -d' ' -f1)" = 7862c86c72f43df3a2d93ddde6f473285b4e2af61b494849846827e513ef6484 ]; then echo "ok $$f"; \
	else curl -fsSL --max-time 300 -o "$$f.part" https://github.com/cli/cli/releases/download/v2.102.0/gh_2.102.0_linux_arm64.tar.gz \
	  && [ "$$(shasum -a 256 "$$f.part" | cut -d' ' -f1)" = 7862c86c72f43df3a2d93ddde6f473285b4e2af61b494849846827e513ef6484 ] \
	  && mv "$$f.part" "$$f" && echo "downloaded $$f (sha256 checked)"; fi

test-cli-tools: cli vmtest-host tools-fixture ## 599h: the tools layer in real VMs through SEAMS only (a local download server for gh's tarball, a fake GitHub with its own CA, a fake gh, a throwaway ssh-agent): the first start's progress lines, a bad checksum refused (the boot goes on), --apply, gh auth status / gh repo view through the placeholder, the ssh client + github.com host keys, off/on across a hibernate+wake (quiet), lab + Debian + Alpine bases, no recipe change
	perl -e 'alarm shift; exec @ARGV' 3600 $(VMTEST_BIN) cli-tools --doz $(CLI_BIN)

test-cli-dotfiles: cli vmtest-host ## 657: your dotfiles in real VMs through LOCAL scratch repositories only (git reads a scratch config): a repository with an install script (the lab, root) and one without (claude-code, the agent) — applied at the first start (steps, the boot log), nothing of Dozable's overwritten (~/.claude, the launcher, ~/.config/opencode), a file of yours kept, the stock .bashrc replaced and kept; an untrusted repository refused off a terminal (create, --update); --update links the new and drops the removed; a wake or a cold start never applies again; the agent still starts; the setting and --dotfiles none (prepares claude-code)
	perl -e 'alarm shift; exec @ARGV' 5400 $(VMTEST_BIN) cli-dotfiles --doz $(CLI_BIN)

test-cli-access: cli vmtest-host ## 599e: the Access step through SEAMS only (a fake GitHub API with its own CA, a fake gh, a throwaway ssh-agent; no VM): onboard --yes confirms GitHub (login + scopes) and SSH (N keys) and writes them as the defaults; a refused token and a missing agent are skipped with the reason (exit 0); doz access / access set (a fine-grained key: repositories it sees); no token anywhere
	perl -e 'alarm shift; exec @ARGV' 600 $(VMTEST_BIN) cli-access --doz $(CLI_BIN)

test-cli-quickadd: cli vmtest-host ## 599c: doz new — what it chose, created + started, a command runs, <projects_dir>/<name> is its /workspace; again → -2; --isolated/--name/--json; a taken name; pi without an API-key account; attached on a terminal (lab, a scratch projects folder)
	perl -e 'alarm shift; exec @ARGV' 900 $(VMTEST_BIN) cli-quickadd --doz $(CLI_BIN)

test-cli-tmux: cli vmtest-host ## 599 (594.B3): sessions.tmux — a lab shell and Claude Code inside tmux (within deckhold): attach/detach, hibernate/wake, saved screens, a copy and xdg-open through tmux, no tmux in the image (prepares claude-code; network)
	perl -e 'alarm shift; exec @ARGV' 2400 $(VMTEST_BIN) cli-tmux --doz $(CLI_BIN)

test-cli-tmux38: cli vmtest-host ## Dozable's tmux 3.8 (the tools layer) on a Debian and an Alpine base (prepares both; network): the session in tmux 3.8, the conf on 3.8 and the distro's tmux, a copy (OSC 52, xclip) and xdg-open through it (seams), the theme reported to a pane, OSC 7501 measured, a session in the distro's older tmux kept and ended
	perl -e 'alarm shift; exec @ARGV' 3600 $(VMTEST_BIN) cli-tmux38 --doz $(CLI_BIN)

pullbench: vmtest-host ## 594 D12: pull the node base with 3 vs 6 concurrent layer downloads into fresh stores (network; ROUNDS=3)
	$(VMTEST_BIN) pullbench --rounds $(or $(ROUNDS),3)

test-vm-claude: cli vmtest-host ## 588 Claude credentials: the proxy's classifier (allow/strict), a placeholder across a daemon restart, revoke on shutdown, no token on disk — a FAKE key, nobody's login (DOZ_TEST_CLAUDE_LOGIN=1 adds this Mac's login, read-only)
	perl -e 'alarm shift; exec @ARGV' 1500 $(VMTEST_BIN) claude --doz $(CLI_BIN) --store "$(CLAUDETEST_STORE)"

test-vm-templates: cli vmtest-host ## 593 templates and duplicates on pi: a template holds the root disk only (never the state disk); duplicate's new workspace and fresh (or --copy-state) state disk
	perl -e 'alarm shift; exec @ARGV' 2400 $(VMTEST_BIN) templates --doz $(CLI_BIN) --store "$(TEMPLATES_STORE)"

deckhold: ## Rebuild the deckhold guest binary, install it as the committed resource, refresh PROVENANCE.md
	Guest/deckhold/build.sh
	cp $(DECKHOLD_OUT) $(DECKHOLD_RES)
	@Scripts/deckhold-provenance.sh

deckhold-snapshot-check: ## 610: deckhold's SNAPSHOT replayed on a fresh emulator equals its own screen, cell by cell, after resizes (fixed cases + a seeded fuzz; on the Mac, the pinned ghostty)
	Guest/deckhold/test/run.sh $(or $(ITERATIONS),20000)

deckhold-status-check: ## 612: deckhold's OSC 7501 consumer — the query answered, the records' rules and limits, invalid input discarded, cut at every offset + a seeded fuzz (on the Mac, the pinned ghostty)
	ONLY=status Guest/deckhold/test/run.sh

deckhold-grid-check: ## 648: deckhold's GRID — every row's text is the holder's screen, colours/flags/cursor, the gen (unchanged answers unchanged), the limits, WATCH/INFO announce it, a seeded fuzz (on the Mac, the pinned ghostty)
	ONLY=grid Guest/deckhold/test/run.sh $(or $(ITERATIONS),2000)

deckhold-mac: ## Build deckhold for THIS Mac (sessions on the Mac itself): deckhold.c + the pinned ghostty's macOS library, the Mac's clang → .build/deckhold-mac/deckhold-mac (not committed; make deckhold first, for the toolchain)
	Guest/deckhold/build-mac.sh

deckhold-mac-check: deckhold-mac ## deckhold on the Mac: the status, grid and snapshot checks, then mac-smoke.sh (serve, ls, dump, pipe, two viewers, the exit recorded, SIGTERM hangs the program up)
	ONLY=status Guest/deckhold/test/run.sh
	ONLY=grid Guest/deckhold/test/run.sh $(or $(ITERATIONS),2000)
	Guest/deckhold/test/run.sh $(or $(ITERATIONS),20000)
	Guest/deckhold/test/mac-smoke.sh

deckhold-verify: ## Rebuild deckhold from scratch and check the committed bytes match (slow: pinned Zig + ghostty)
	FORCE=1 Guest/deckhold/build.sh
	@cmp $(DECKHOLD_OUT) $(DECKHOLD_RES) && echo "ok deckhold: the committed binary is exactly what the pinned source builds"

# dozchat — the chat-room member every sandbox and every fenced session gets (Guest/dozchat/, one C file). The guest
# binary is committed (static aarch64-linux-musl, the pinned Zig — build.sh fetches it when missing); the Mac's is built
# per release and never committed. dozchat-check: the unit check under ASan + UBSan with a seeded fuzz.
dozchat: ## Rebuild the dozchat guest binary (static, pinned Zig), install it as the committed resource, refresh PROVENANCE.md
	Guest/dozchat/build.sh
	cp $(DOZCHAT_OUT) $(DOZCHAT_RES)
	@Scripts/dozchat-provenance.sh

dozchat-verify: ## Rebuild dozchat from scratch and check the committed bytes match
	FORCE=1 Guest/dozchat/build.sh
	@cmp $(DOZCHAT_OUT) $(DOZCHAT_RES) && echo "ok dozchat: the committed binary is exactly what the pinned source builds"

dozchat-mac: ## Build dozchat for THIS Mac (a fenced session's dozchat): the Mac's cc → .build/dozchat-mac/dozchat-mac (not committed)
	Guest/dozchat/build-mac.sh

dozchat-linux-x86_64: ## dozchat for agents OUTSIDE Dozable on x86_64 Linux: static x86_64-linux-musl, the same source, flags and pinned Zig → .build/dozchat-linux-x86_64/dozchat (not committed, never in a sandbox; a release asset)
	FORCE=1 Guest/dozchat/build.sh x86_64
	@grep -qF "| x86_64 sha256 | \`$$(shasum -a 256 .build/dozchat-linux-x86_64/dozchat | cut -d' ' -f1)\` |" Guest/dozchat/PROVENANCE.md \
	  && echo "ok dozchat-linux-x86_64: the bytes Guest/dozchat/PROVENANCE.md records"

dozchat-check: ## dozchat's unit check under AddressSanitizer + UndefinedBehaviorSanitizer: fixed vectors, then a seeded fuzz (ITERATIONS, default 25000)
	Guest/dozchat/test/run.sh

doznet: ## Rebuild the doznet guest binary (580), install it as the committed resource, refresh PROVENANCE.md
	Guest/doznet/build.sh
	cp $(DOZNET_OUT) $(DOZNET_RES)
	@Scripts/doznet-provenance.sh

doznet-verify: ## Rebuild doznet from scratch and check the committed bytes match
	FORCE=1 Guest/doznet/build.sh
	@cmp $(DOZNET_OUT) $(DOZNET_RES) && echo "ok doznet: the committed binary is exactly what the pinned source builds"

dozview: ## Rebuild the dozview guest binary (599g: the workspace rules' view), install it as the committed resource, refresh PROVENANCE.md
	Guest/dozview/build.sh
	cp $(DOZVIEW_OUT) $(DOZVIEW_RES)
	@Scripts/dozview-provenance.sh

dozview-verify: ## Rebuild dozview from scratch and check the committed bytes match
	FORCE=1 Guest/dozview/build.sh
	@cmp $(DOZVIEW_OUT) $(DOZVIEW_RES) && echo "ok dozview: the committed binary is exactly what the pinned source builds"

tmux: ## Rebuild the guest tmux (3.8, static, from sha256-pinned sources with the pinned Zig), install it as the committed resource, refresh PROVENANCE.md
	Guest/tmux/build.sh
	cp $(TMUX_OUT) $(TMUX_RES)
	@Scripts/tmux-provenance.sh

tmux-verify: ## Rebuild the guest tmux from its pinned sources, from scratch, and check the committed bytes match
	FORCE=1 Guest/tmux/build.sh
	@cmp $(TMUX_OUT) $(TMUX_RES) && echo "ok tmux: the committed binary is exactly what the pinned sources build"

sound-kernel: vmtest-host ## 667: build the sound kernel from source (Guest/sound-kernel/, twice, in a throwaway ubuntu VM; network; ~8 min) into SOUND_KERNEL_OUT (default .build/sound-kernel) and check its sha256 is SoundKernel.sha256 — CI: .github/workflows/sound-kernel.yml
	Scripts/sound-kernel.sh

docs-drift-check: ## 589: the CLI reference's documented command names vs real `doz --help` (cheap; names only); the user manual's commands, flags, settings and links (docs/manual)
	@JOBS=$(JOBS) SWIFT_BUILD_SYSTEM="$(SWIFT_BUILD_SYSTEM)" Scripts/docs-drift-check.sh

docs: docs-drift-check ## 589: build the static docs site (DocC) into DOCC_OUT (default .docc-build); DOCC_BASE_PATH for hosting (default /DozableKit/)
	swift package dump-symbol-graph --minimum-access-level public
	@rm -rf "$(DOCC_SYMBOLS_LIB)" && mkdir -p "$(DOCC_SYMBOLS_LIB)"
	cp "$(DOCC_SYMBOLS_ALL)/DozableKit.symbols.json" "$(DOCC_SYMBOLS_LIB)/"
	rm -rf "$(DOCC_OUT)"
	xcrun docc convert "$(DOCC_CATALOG)" \
	  --analyze \
	  --fallback-display-name DozableKit \
	  --fallback-bundle-identifier org.dozablekit.docs \
	  --fallback-bundle-version 1.0.0 \
	  --additional-symbol-graph-dir "$(DOCC_SYMBOLS_LIB)" \
	  --output-path "$(DOCC_OUT)" \
	  --transform-for-static-hosting \
	  --hosting-base-path "$(DOCC_BASE_PATH)"
	@echo "ok docs: built $(DOCC_OUT) (hosting base path $(DOCC_BASE_PATH))"

docs-preview: docs ## 589: build, then serve the docs site locally (127.0.0.1:DOCC_PREVIEW_PORT, default 8000)
	@echo "docs-preview: http://127.0.0.1:$(DOCC_PREVIEW_PORT)/documentation/dozablekit/  (Ctrl-C to stop)"
	python3 -m http.server $(DOCC_PREVIEW_PORT) --bind 127.0.0.1 --directory "$(DOCC_OUT)"

audit-resolved: ## (app gate) this repo pins no workspace library — the ship's app gate calls it
	@echo "ok audit-resolved: dozer-sandbox pins no workspace library"

# ── Version (602) ────────────────────────────────────────────────────────────
# The app's VERSION file is what a feature claims (workspace `Scripts/feature-bump` runs `make bump`)
# and what `make cli` / `install-cli` stamp beside the binary; `make release VERSION=X.Y.Z` is given the
# release's version explicitly by the ship.
bump: ## Bump the patch version in VERSION (0.23.0 → 0.23.1)
	@V=$$(cat VERSION); \
	MAJOR=$$(echo $$V | cut -d. -f1); MINOR=$$(echo $$V | cut -d. -f2); PATCH=$$(echo $$V | cut -d. -f3); \
	NEW="$$MAJOR.$$MINOR.$$((PATCH + 1))"; echo "$$NEW" > VERSION; echo "  doz $$V → $$NEW"

bump-minor: ## Bump the minor version in VERSION (0.23.1 → 0.24.0)
	@V=$$(cat VERSION); \
	MAJOR=$$(echo $$V | cut -d. -f1); MINOR=$$(echo $$V | cut -d. -f2); \
	NEW="$$MAJOR.$$((MINOR + 1)).0"; echo "$$NEW" > VERSION; echo "  doz $$V → $$NEW"
