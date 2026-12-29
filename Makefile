SHELL := /bin/bash
.SHELLFLAGS := -eu -o pipefail -c

# Paths are relative to ./AltTab (xcodebuild runs there). Override for isolated runs, e.g.
#   make test-coverage DERIVED_DATA=/abs/path/dd RESULT_BUNDLE=/abs/path/cov.xcresult
DERIVED_DATA ?= build
RESULT_BUNDLE ?= build/coverage.xcresult
COVERAGE_MIN ?= 75
RESULT_PATH = $(if $(filter /%,$(RESULT_BUNDLE)),,AltTab/)$(RESULT_BUNDLE)
COVERAGE_TARGET ?= AltTab.app
# Short commit shown in the Debug build label; a `git archive` export has no .git, so pass GIT_COMMIT=<hash>.
GIT_COMMIT ?= $(shell git rev-parse --short HEAD 2>/dev/null)
XCODEBUILD :=xcodebuild -project AltTab.xcodeproj -scheme AltTab -derivedDataPath $(DERIVED_DATA)
# App builds are signed with the local self-signed identity when it is in the keychain, so TCC grants
# (Accessibility, Screen Recording) survive rebuilds. Without it (CI, other machines) builds stay ad hoc.
# Tests stay ad hoc. See docs/dev-signing.md.
SIGN_IDENTITY ?= AltTab Local Dev
HAS_SIGN_IDENTITY := $(shell security find-certificate -c "$(SIGN_IDENTITY)" >/dev/null 2>&1 && echo yes)
SIGN_ARGS := $(if $(HAS_SIGN_IDENTITY),CODE_SIGN_IDENTITY="$(SIGN_IDENTITY)" CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM= OTHER_CODE_SIGN_FLAGS=--timestamp=none)
export SIGN_ARGS
# Full xcodebuild output goes to one log per operation (xcodebuild-<target>.log); the console gets
# the filtered lines. Exit code is preserved.
LOG_DIR ?= $(CURDIR)/AltTab/build
XC_LOG = $(LOG_DIR)/xcodebuild-$@.log
XC_FILTER := 'error:|warning:|Test Suite .* (passed|failed)|\*\* .* (SUCCEEDED|FAILED)|Executed [0-9]+ tests'

# xcodebuild targets share derived data, and coverage-check reads the bundle test-coverage writes:
# never run this Makefile's targets in parallel, even under `make -j` or MAKEFLAGS=-jN.
.NOTPARALLEL:

.PHONY: help build build-release build-debug test test-coverage coverage-check analyze lint ci release-symbols fixture fixture-check fixture-corpus canary sanitize install run run-release run-debug logs clean icon screenshots

help: ##@Helper Display all commands and descriptions
	@printf "\n"
	@awk 'BEGIN {FS = ":.*##@"} \
	/^[.a-zA-Z_-]+:.*?##@/ { \
		split($$2, parts, " "); \
		section = parts[1]; \
		description = substr($$2, length(section) + 2); \
		sections[section] = sections[section] sprintf("\033[36m%-15s\033[0m %s\n", $$1, description); \
	} \
	END { \
		for (section in sections) { \
			printf "\033[1m%s\033[0m\n", section; \
			printf "%s\n", sections[section]; \
		} \
	}' $(MAKEFILE_LIST)

build: ##@App Build the app (Release)
	./build.sh build

build-release: build ##@App Build the app (Release - alias)

build-debug: ##@App Build the app (Debug)
	@echo "Building AltTab (Debug)..."
	@mkdir -p $(dir $(XC_LOG))
	@cd AltTab && rc=0; $(XCODEBUILD) -configuration Debug $(SIGN_ARGS) ALTTAB_GIT_COMMIT="$(GIT_COMMIT)" build > $(XC_LOG) 2>&1 || rc=$$?; \
		grep -E $(XC_FILTER) $(XC_LOG) || true; exit $$rc
	@echo "Debug build complete: $(DERIVED_DATA)/Build/Products/Debug/AltTab.app (relative to AltTab/)"

test: ##@Testing Run unit tests
	@echo "Running unit tests..."
	@mkdir -p $(dir $(XC_LOG))
	@cd AltTab && rc=0; $(XCODEBUILD) test -configuration Debug -destination 'platform=macOS' > $(XC_LOG) 2>&1 || rc=$$?; \
		grep -E $(XC_FILTER) $(XC_LOG) || true; exit $$rc

test-coverage: ##@Testing Run tests with code coverage (writes RESULT_BUNDLE)
	@echo "Running tests with coverage..."
	@mkdir -p $(dir $(XC_LOG))
	@rm -rf $(RESULT_PATH)
	@cd AltTab && rc=0; $(XCODEBUILD) test -configuration Debug -destination 'platform=macOS' \
		-enableCodeCoverage YES -resultBundlePath $(RESULT_BUNDLE) > $(XC_LOG) 2>&1 || rc=$$?; \
		grep -E $(XC_FILTER) $(XC_LOG) || true; exit $$rc

coverage-check: ##@Testing Print line coverage of the app target from RESULT_BUNDLE; fail below COVERAGE_MIN
	@python3 .github/scripts/coverage_check.py $(RESULT_PATH) --target $(COVERAGE_TARGET) --min $(COVERAGE_MIN) $(if $(REPORT_ONLY),--report-only)

analyze: ##@Quality Run the Xcode static analyzer (Release)
	@echo "Running static analysis..."
	@mkdir -p $(dir $(XC_LOG))
	@cd AltTab && rc=0; $(XCODEBUILD) -configuration Release analyze > $(XC_LOG) 2>&1 || rc=$$?; \
		grep -E $(XC_FILTER) $(XC_LOG) || true; exit $$rc

lint: ##@Quality Run SwiftLint
	@echo "Running SwiftLint..."
	swiftlint lint --config .swiftlint.yml --strict 2>&1

ci: lint fixture-check analyze test-coverage coverage-check build release-symbols ##@Quality Everything CI and dev.yml run (push/PR + on demand)

RELEASE_APP ?= AltTab/build/Build/Products/Release/AltTab.app

release-symbols: ##@Quality Fail if the Release binary carries Debug-only code or links the window-ID SPI (RELEASE_APP overrides the path)
	@dir="$(RELEASE_APP)/Contents/MacOS"; \
	test -f "$$dir/AltTab" || { echo "no binary at $$dir/AltTab (make build first)"; exit 1; }; \
	pattern='TraceRecorder|TracingWindow|TraceSession|TraceEncoder|TraceLine|HangWatchdog|WindowDiagnostics|DebugEventLog|PrivateLogFile'; \
	for bin in "$$dir"/*; do \
		found=$$( { nm "$$bin" 2>/dev/null; strings "$$bin"; } | grep -E "$$pattern" || true); \
		if [ -n "$$found" ]; then echo "$$bin carries Debug-only code:"; echo "$$found" | head -5; exit 1; fi; \
		if nm -u "$$bin" 2>/dev/null | grep -q AXUIElementGetWindow; then \
			echo "$$bin links _AXUIElementGetWindow directly: without it the app would not load (08-10)"; exit 1; fi; \
	done; \
	echo "release-symbols: no Debug-only code, no directly linked window-ID SPI in $$dir"

# Replay fixtures (08-03). Python runs in uv's ephemeral env when uv is installed, else the system python3 (CI).
PY ?= $(shell command -v uv >/dev/null 2>&1 && echo "uv run --no-project python" || echo python3)

fixture: ##@Testing Import a saved trace as a fixture: make fixture TRACE=<file.jsonl.gz> NAME=<slug>
	@test -n "$(TRACE)" -a -n "$(NAME)" || { echo "usage: make fixture TRACE=<saved .jsonl.gz> NAME=<slug>"; exit 1; }
	@$(PY) scripts/fixture.py import --trace "$(TRACE)" --name "$(NAME)"

fixture-check: ##@Quality Scrub every committed fixture (allow-list, size, files) and run the fixture tool's tests
	@$(PY) scripts/fixture.py check
	@$(PY) -m unittest discover -s scripts/tests -q

fixture-corpus: ##@Testing Rebuild the reconstructed Phase 7 switch fixtures from scripts/corpus (keeps expect/README)
	@for log in scripts/corpus/*.log; do name=$$(basename "$$log" .log); \
		$(PY) scripts/fixture.py from-event-log --log "$$log" --name "$$name" --keep-docs \
			--note "reconstructed Phase 7 case, see scripts/corpus/README.md"; done

# Sanitizers (08-05, founder answer 9): local only, never in CI. Required before a release and for tracker or switch
# changes. Thread Sanitizer and Address Sanitizer cannot run together: two runs, each in its own derived data.
SANITIZE_DD ?= $(or $(TMPDIR),/tmp/)alttab-sanitize-dd

sanitize: ##@Quality Full test suite under Thread Sanitizer, then Address + Undefined Behavior Sanitizers (local only)
	@mkdir -p $(LOG_DIR) $(SANITIZE_DD)-probe
	@printf 'int main(void){return 0;}\n' > $(SANITIZE_DD)-probe/probe.c; status=0; \
	for run in "tsan|thread|-enableThreadSanitizer YES" \
	           "asan|address,undefined|-enableAddressSanitizer YES -enableUndefinedBehaviorSanitizer YES"; do \
		name=$${run%%|*}; rest=$${run#*|}; flags=$${rest%%|*}; options=$${rest#*|}; \
		log=$(LOG_DIR)/xcodebuild-sanitize-$$name.log; \
		if ! { xcrun clang -fsanitize=$$flags -o $(SANITIZE_DD)-probe/$$name $(SANITIZE_DD)-probe/probe.c 2>/dev/null \
			&& perl -e 'alarm 20; exec @ARGV' $(SANITIZE_DD)-probe/$$name 2>/dev/null; }; then \
			echo "sanitize: $$name UNAVAILABLE: an empty program built with -fsanitize=$$flags crashes or hangs on"; \
			echo "  macOS $$(sw_vers -productVersion) with $$(xcodebuild -version | head -1); the suite was not run under it."; \
			status=1; continue; \
		fi; \
		echo "sanitize: running the suite under $$name..."; rc=0; \
		(cd AltTab && xcodebuild -project AltTab.xcodeproj -scheme AltTab -derivedDataPath $(SANITIZE_DD)-$$name test \
			-configuration Debug -destination 'platform=macOS' $$options > $$log 2>&1) || rc=$$?; \
		grep -E 'Sanitizer|runtime error:|SUMMARY:|Executed [0-9]+ tests|\*\* TEST' $$log | sort -u || true; \
		if [ $$rc -eq 0 ]; then echo "sanitize: $$name clean"; else echo "sanitize: $$name FAILED (log $$log)"; status=1; fi; \
	done; exit $$status

# Live macOS canaries (08-04): opt-in, never in test/ci. Own windows only. Separate derived data (never AltTab/build,
# where the founder's app runs); signed like build-debug so the Accessibility grant of the local identity applies.
CANARY_DD ?= $(or $(TMPDIR),/tmp/)alttab-canary-dd

canary: ##@Testing Live macOS assumption checks A1-A13 (DISRUPTIVE=1 adds focus/fullscreen/Space; CANARY_EXPECTATIONS=<file>)
	@echo "Running macOS canaries (derived data: $(CANARY_DD))..."
	@mkdir -p $(LOG_DIR)
	@cd AltTab && rc=0; TEST_RUNNER_ALTTAB_CANARY=1 TEST_RUNNER_ALTTAB_CANARY_DISRUPTIVE=$(DISRUPTIVE) \
		TEST_RUNNER_ALTTAB_CANARY_EXPECTATIONS=$(CANARY_EXPECTATIONS) TEST_RUNNER_ALTTAB_CANARY_LOG_DIR=$(CANARY_LOG_DIR) \
		xcodebuild -project AltTab.xcodeproj -scheme AltTab -derivedDataPath $(CANARY_DD) test -configuration Debug \
		-destination 'platform=macOS' $(SIGN_ARGS) -only-testing:AltTabTests/CanaryTests > $(XC_LOG) 2>&1 || rc=$$?; \
		grep -E 'MACOS CHANGED|canary (setup|inconclusive):|Test Case .* (passed|failed|skipped)|Executed [0-9]+ tests|error:' $(XC_LOG) || true; \
		echo "Canary traces: ~/Library/Logs/AltTab/canary/"; exit $$rc

install: ##@App Install the app
	./build.sh install

run: ##@App Run the app (Release)
	@echo "Launching AltTab..."
	open "AltTab/build/Build/Products/Release/AltTab.app"

run-release: run ##@App Run the app (Release - alias)

run-debug: build-debug ##@App Run in debug mode with logging
	@echo "Stopping any running instances..."
	@pkill -9 AltTab 2>/dev/null || true
	@sleep 0.5
	@rm -f /tmp/alttab-debug.log
	@echo "Starting AltTab in debug mode (logging to /tmp/alttab-debug.log)..."
	@echo "Press Ctrl+C to stop tailing (app will keep running)"
	@AltTab/build/Build/Products/Debug/AltTab.app/Contents/MacOS/AltTab > /tmp/alttab-debug.log 2>&1 &
	@echo "AltTab started (PID: $$!). Logs: /tmp/alttab-debug.log"
	@sleep 1
	@tail -f /tmp/alttab-debug.log

logs: ##@Debug Show debug logs
	@tail -f /tmp/alttab-debug.log

clean: ##@App Clean build artifacts
	./build.sh clean

icon: ##@App Regenerate icon PNGs from icon_base.svg (needs rsvg-convert; Contents.json is checked in)
	@command -v rsvg-convert >/dev/null || { echo "rsvg-convert not found (brew install librsvg); the checked-in PNGs are unchanged."; exit 1; }
	@echo "Generating macOS app icon..."
	@ICONDIR=AltTab/AltTab/Assets.xcassets/AppIcon.appiconset; \
	for size in 16 32 64 128 256 512 1024; do \
		rsvg-convert -w $$size -h $$size icon_base.svg -o $$ICONDIR/icon_$${size}x$${size}.png; \
		echo "  Generated $${size}x$${size}"; \
	done
	@echo "App icon generated."

SCREENSHOT_DD ?= $(or $(TMPDIR),/tmp)alttab-screenshots-dd

screenshots: ##@Testing Render README screenshots from the real panel with fake data (Screenshots/switcher.png)
	@echo "Rendering screenshots (scratch derived data: $(SCREENSHOT_DD))..."
	@mkdir -p $(LOG_DIR) Screenshots
	@cd AltTab && rc=0; TEST_RUNNER_ALTTAB_SCREENSHOT_DIR=$(CURDIR)/Screenshots \
		xcodebuild -project AltTab.xcodeproj -scheme AltTab -derivedDataPath $(SCREENSHOT_DD) test \
		-configuration Debug -destination 'platform=macOS' -only-testing:AltTabTests/SwitcherScreenshotTests \
		> $(XC_LOG) 2>&1 || rc=$$?; grep -E $(XC_FILTER) $(XC_LOG) || true; exit $$rc

reset-perms: ##@Debug Deep clean TCC cache and build artifacts
	@echo "Killing AltTab..."
	@pkill -9 AltTab 2>/dev/null || true
	@sleep 0.5
	@echo "Resetting TCC permissions..."
	tccutil reset ScreenCapture com.alttab.app 2>/dev/null || echo "  (not in TCC database yet)"
	tccutil reset Accessibility com.alttab.app 2>/dev/null || echo "  (not in TCC database yet)"
	@sleep 1
	@echo "Cleaning build directory..."
	@rm -rf AltTab/build
	@echo "Done. Run 'make run-debug' next."

reset-perms-deep: ##@Debug Deep clean TCC cache and build artifacts
	@echo "Killing AltTab..."
	@pkill -9 AltTab 2>/dev/null || true
	@sleep 0.5
	@echo "Resetting TCC permissions..."
	@tccutil reset ScreenCapture com.alttab.app 2>/dev/null || echo "  (not in TCC database yet)"
	@tccutil reset Accessibility com.alttab.app 2>/dev/null || echo "  (not in TCC database yet)"
	@echo "Clearing TCC ad-hoc signature cache..."
	@rm -rf ~/Library/Application\ Support/com.apple.TCC/AdhocSignatureCache/* 2>/dev/null || true
	@echo "Restarting TCC daemon..."
	@sudo killall -9 tccd 2>/dev/null || true
	@sleep 1
	@echo "Cleaning build directory..."
	@rm -rf AltTab/build
	@rm -rf ~/Library/Developer/Xcode/DerivedData/AltTab-* 2>/dev/null || true
	@echo "Done. Run 'make run-debug' next."
