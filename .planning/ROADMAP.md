# Roadmap: AltTab Production Refactor

## Overview

Transform AltTab from working prototype to production-grade macOS utility through systematic refactoring. Five phases deliver clean architecture, comprehensive testing, quality assurance, complete documentation, and professional build pipeline while preserving all existing functionality.

## Phases

**Phase Numbering:**
- Integer phases (1, 2, 3): Planned milestone work
- Decimal phases (2.1, 2.2): Urgent insertions (marked with INSERTED)

Decimal phases appear between their surrounding integers in numeric order.

- [x] **Phase 1: Architecture Foundation** - Refactor to MVVM with protocol abstractions and robust window tracking
- [x] **Phase 2: Testing Infrastructure** - Build comprehensive test coverage with unit and integration tests
- [x] **Phase 3: Quality Assurance** - Fix bugs, eliminate violations, achieve zero defects
- [x] **Phase 4: Documentation** - Complete architecture diagrams, docstrings, and developer docs
- [x] **Phase 5: Build & Assets** - Professional CI/CD pipeline and app icon design
- [x] **Phase 6: Core Switcher Correctness** - Fix what is broken in the core loop (ARCH-REVIEW P0: R1-R4, R13) and reach 60% coverage
- [x] **Phase 7: Window Tree** - Own, maintain and groom the window model: app→windows tree + window recency order, all windows (every Space, hidden, minimized, fullscreen), activation across Spaces

- [x] **Phase 8: macOS Behaviour Harness** - Record real macOS API behaviour (AX, CGWindowList, Spaces, SkyLight) from the running app, replay it as behavioural tests, add live canary checks of our assumptions; strict native standards

## Phase Details

### Phase 1: Architecture Foundation
**Goal**: Refactor existing code to clean MVVM architecture with protocol abstractions and accurate real-time window tracking
**Depends on**: Nothing (first phase)
**Requirements**: ARCH-01, ARCH-02, ARCH-03, ARCH-04, ARCH-05, ARCH-06, ARCH-07, ARCH-08, ARCH-09, ARCH-10, ARCH-11, TRACK-01, TRACK-02, TRACK-03, TRACK-04, TRACK-05, TRACK-06, TRACK-07, TRACK-08, TRACK-09, TRACK-10
**Success Criteria** (what must be TRUE):
  1. WindowModel god object is decomposed into focused services following Single Responsibility Principle
  2. System APIs (WindowEnumerating, AccessibilityService, ThumbnailCapturing) are abstracted behind protocols
  3. All dependencies injected via constructors, no global state or singletons remain
  4. Views depend only on ViewModels, ViewModels depend only on Services (clear layer separation)
  5. MRU order updates immediately when user switches windows or apps, reflecting accurate real-time state
  6. Window focus changes, creation, destruction, and app activation events tracked via AXObserver and NSWorkspace
**Plans**: 4 plans

Plans:
- [x] 01-01-PLAN.md — Define protocol abstractions and create AccessibilityService, WindowEnumerationService, ThumbnailRepository
- [x] 01-02-PLAN.md — Extract MRUTracker and WindowTracker with AXObserver/NSWorkspace tracking
- [x] 01-03-PLAN.md — Refactor WindowCapture/WindowActivator to protocol DI, create SwitcherViewModel
- [x] 01-04-PLAN.md — Wire DI composition root in AppDelegate, remove WindowModel god object

### Phase 2: Testing Infrastructure
**Goal**: Establish comprehensive test coverage with mocked system APIs enabling confident refactoring
**Depends on**: Phase 1
**Requirements**: TEST-01, TEST-02, TEST-03, TEST-04, TEST-05, TEST-06, TEST-07, TEST-08, TEST-09, TEST-10
**Success Criteria** (what must be TRUE):
  1. XCTest target exists in Xcode project and executes via Makefile
  2. All ViewModels have 100% unit test coverage with mocked service dependencies
  3. Window filtering logic (layer checks, bounds validation) has comprehensive unit tests
  4. Window sorting (MRU priority, visible-over-minimized) has unit tests covering all edge cases
  5. Integration tests verify AXObserver callbacks and NSWorkspace notifications update MRU correctly
  6. Code coverage reports show 60-80% overall coverage minimum
**Plans**: 4 plans

Plans:
- [x] 02-01-PLAN.md — Create XCTest target, mock implementations for all 6 protocols, and test helpers
- [x] 02-02-PLAN.md — Unit tests for MRUTracker and WindowEnumerationService (filtering/sorting)
- [x] 02-03-PLAN.md — Unit tests for SwitcherViewModel, ThumbnailRepository, WindowActivator
- [x] 02-04-PLAN.md — Integration tests for observer lifecycle, enumeration pipeline, coverage setup

### Phase 3: Quality Assurance
**Goal**: Achieve zero defects, zero violations, and fix all known bugs
**Depends on**: Phase 2
**Requirements**: QA-01, QA-02, QA-03, QA-04, QA-05, QA-06, QA-07, QA-08
**Success Criteria** (what must be TRUE):
  1. SwiftLint runs clean with zero warnings on all source files
  2. Window enumeration shows all valid windows (fix 68% filtering issue)
  3. Permission polling eliminated, no more expensive SCShareableContent.current calls in timer
  4. No force unwraps remain except where documented safe with rationale comments
  5. Static analysis shows zero warnings in Xcode
  6. All known bugs from CONCERNS.md are resolved and verified with tests
**Plans**: 3 plans

Plans:
- [x] 03-01-PLAN.md — SwiftLint configuration, fix all lint violations, replace force unwraps
- [x] 03-02-PLAN.md — Fix window filtering, eliminate permission polling, hotkey thread safety
- [x] 03-03-PLAN.md — Enable Xcode static analysis, warnings-as-errors, end-to-end QA verification

### Phase 4: Documentation
**Goal**: Complete architecture documentation, API docs, and developer onboarding materials
**Depends on**: Phase 3
**Requirements**: DOCS-01, DOCS-02, DOCS-03, DOCS-04, DOCS-05, DOCS-06, DOCS-07, DOCS-08
**Success Criteria** (what must be TRUE):
  1. Structurizr DSL workspace.dsl file exists with C1 (System Context), C2 (Container), C3 (Component) diagrams
  2. All public APIs (classes, protocols, methods) have complete docstring documentation
  3. Complex logic sections have rationale comments explaining WHY decisions were made
  4. README.md exists with project overview, build instructions, permissions setup, and architecture summary
  5. .planning/architecture/ directory contains up-to-date architecture documentation
**Plans**: 2 plans

Plans:
- [x] 04-01: C4 workspace, as-built codebase docs, honest README, requirements traceability
- [x] 04-02: Docstrings + rationale comments

### Phase 5: Build & Assets
**Goal**: Production-ready build configurations, CI pipeline, and professional app icon
**Depends on**: Phase 4
**Requirements**: BUILD-01, BUILD-02, BUILD-03, BUILD-04, BUILD-05, BUILD-06, BUILD-07, ASSET-01, ASSET-02, ASSET-03, ASSET-04, ASSET-05
**Success Criteria** (what must be TRUE):
  1. Debug and Release build configurations work with appropriate compiler flags and optimizations
  2. GitHub Actions CI runs on every push and fails if tests fail or coverage drops below 60%
  3. CI pipeline runs SwiftLint and static analysis automatically
  4. Professional app icon (512x512 base with all sizes) integrated into Assets.xcassets
  5. App builds and runs correctly with new icon visible in Finder and Applications folder
**Plans**: 2 plans

Plans:
- [x] 05-01: Build configs, GitHub Actions CI, coverage gate, icon Contents.json
- [~] 05-02: DESCOPED 2026-12-21 (founder): personal app, never distributed; no Developer ID / notarization. Only open question: stable local signing so TCC grants survive rebuilds

### Phase 6: Core Switcher Correctness
**Goal**: The core loop works as users expect: click to switch, fresh thumbnails, no stale sessions, no main-thread stalls from hung apps
**Depends on**: Phase 5 (CI gate)
**Source**: .planning/codebase/ARCH-REVIEW.md §4 (Q1-Q5, Q9, Q10, P1) and §6 (R1-R4, R13)
**Success Criteria** (what must be TRUE):
  1. Clicking a thumbnail activates that window (R1)
  2. A completion from an older switcher session never changes the current one (R2)
  3. Thumbnails refresh on every open; closed windows are evicted (R3)
  4. A hung app cannot block the switcher: AX messaging timeout set, enumeration off the tap path (R4)
  5. Hotkey state machine extracted and every transition unit-tested (R13)
  6. WindowTracker observers removed by token; AX observers re-armed after the Accessibility grant (Q4, Q5)
  7. make ci green, including app line coverage >= 60%
**Plans**: 5 plans

Plans:
- [x] 06-01: HotkeyStateMachine + click-to-switch
- [x] 06-02: session token + thumbnail freshness
- [x] 06-03: AX timeout + off-main collection
- [x] 06-04: tracker lifecycle
- [x] 06-05: Codex review fixes + test-host hygiene

### Phase 7: Window Tree
**Goal**: AltTab works as a proper WINDOW switcher. Because macOS does not keep a usable window list, AltTab keeps its own model and keeps it correct.
**Depends on**: Phase 6
**Direction (founder, 2026-12-21)**: keep two structures in sync: (1) the tree app → windows, (2) the order of windows (recency across all apps). Maintain and groom them from every event; this is the core feature. Not in scope: distribution, signing, Q/W/M/H actions.
**Success Criteria** (what must be TRUE):
  1. A single WindowStore owns app→windows and the window recency order; every consumer reads from it (no ad hoc CGWindowList scans on the hotkey path)
  2. The store is updated from events (app launch/terminate/hide/unhide/activate, AX window created/destroyed/minimized/deminimized/focused/title changed, Space changes) and groomed by reconciliation, so it never keeps dead windows or misses live ones
  3. Windows on other Spaces, hidden (Cmd-H) apps, minimized windows and fullscreen windows are listed
  4. Order is per-window recency across apps (Alt+Tab goes to the previously focused WINDOW, even within the same app)
  5. Activating a window brings exactly that window forward, switching Space if needed
  6. Store invariants are unit-tested with event sequences; make ci green, coverage >= 60%
**Plans**: 1 done, rest pending founder steering

Plans:
- [x] 07-01: WindowTree model, facts, reconcile (pure, tested)
- [ ] 07-02: WindowStore + event seam + tracker wiring (after steering)
- [ ] 07-03: migrate callers, delete old scans and switcher load queue (after steering)

### Phase 8: macOS Behaviour Harness
**Goal**: Every change and every reported failure leaves a replayable record of how macOS really behaved, so an OS/API change shows up as failing tests, not as a mystery.
**Direction (founder, 2026-12-27)**: harvest data from every change; turn it into behavioural tests; strictest native application standards; "the day macOS changes is coming".
**Success Criteria** (draft, to steer): structured trace capture at the system seams (Debug); trace -> fixture -> replay tests through the real adapters; every Phase 7 founder failure replayed as a fixture; opt-in live canary suite for the macOS assumptions in ADR 0002/0003; strict build settings (Swift 6 strict concurrency, sanitizers) where the APIs allow.
**Plans**: 6/6 complete (08-01 replay spike, 08-02 recorder, 08-03 fixtures, 08-04 canaries, 08-05 Swift 6, 08-06 observability/CI). Known gaps: sanitizers blocked by toolchain (macOS 26.7.3 + Xcode 26.2, retry on Xcode update); XCUITest smoke not added (launches the app).

## Progress

**Execution Order:**
Phases execute in numeric order: 1 → 2 → 3 → 4 → 5 → 6 → 7 (04-02 docstrings run after 6, since 6 rewrites the code they document)

| Phase | Plans Complete | Status | Completed |
|-------|----------------|--------|-----------|
| 1. Architecture Foundation | 4/4 | Complete | 2026-04-07 |
| 2. Testing Infrastructure | 4/4 | Complete | 2026-04-07 |
| 3. Quality Assurance | 3/3 | Complete (3 manual UAT checks pending) | 2026-04-16 |
| 4. Documentation | 2/2 | Complete | 2026-12-21 |
| 5. Build & Assets | 1/1 | Complete (05-02 descoped: no distribution) | 2026-12-21 |
| 6. Core Switcher Correctness | 5/5 | Complete (human UAT pending, 06-HUMAN-UAT.md) | 2026-12-21 |
| 8. macOS Behaviour Harness | 6/6 | Complete (sanitizers blocked by toolchain) | 2026-12-28 |
| 7. Window Tree | 12/12 | Complete (human UAT pending) | 2026-12-27 |
