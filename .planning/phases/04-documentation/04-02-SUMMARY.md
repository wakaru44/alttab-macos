---
phase: 04-documentation
plan: 02
subsystem: documentation
tags: [docstrings, rationale-comments, swift]
dependency_graph:
  requires: [04-01, 06-05]
  provides: [api-docstrings, rationale-comments, dsl-synced-to-6951391]
  affects: [AltTab/AltTab/*.swift, .planning/architecture, .planning/codebase]
key_files:
  modified:
    - AltTab/AltTab/*.swift (23 files, comments only)
    - .planning/architecture/workspace.dsl
    - .planning/architecture/README.md
    - README.md
    - .planning/codebase/{ARCHITECTURE,STRUCTURE,TESTING,CONCERNS}.md
    - .planning/REQUIREMENTS.md
    - .planning/PROJECT.md
decisions:
  - "Comment-only diff enforced by a grep gate; no signature, ordering or whitespace-semantic change"
  - "Rationale comments name the bug or trade-off they prevent (Q5, Q9, A1, P2), so a reader can find the history"
metrics:
  completed: "2026-12-21"
  tasks_completed: 5
  tasks_total: 5
---

# Phase 04 Plan 02: Docstrings and rationale comments Summary

Every non-private type, protocol, method and property in `AltTab/AltTab/*.swift` now has a `///` docstring, and the tricky logic carries WHY comments. The diff is comments only: 303 lines added, 0 deleted.

## Task 0: re-baseline (before the comments)

The code lanes had landed (`1467df8`, `6951391`), so the docs were re-synced first:

- `workspace.dsl` gained `AccessibilityGate`, `AppEnvironment` and `AsyncLimiter` (23 components, every one a Swift type, script-checked) and rewired relationships: gate to `PermissionManager` and `AppDelegate`; `ScreenCaptureSnapshotter` to the limiter; `WindowCapture` cache generations; tracker worker queue. Validated with the Structurizr CLI in Docker (exit 0).
- ARCHITECTURE, STRUCTURE, TESTING, CONCERNS, the architecture README and README now describe `6951391`: committed-switch queue, cache generations, cancellable capture, subscribe-first gate, test-host detection, tracker worker/main split, 200 tests, 68.32 % coverage.

## What was documented

- **Contracts:** `Protocols.swift` (threading and failure behaviour per protocol), `HotkeyDelegate`, `SwitcherViewing` (already), `AXObserverRegistering` split into worker and main calls.
- **Types and members:** all services, the ViewModel, controller, views, settings and menu, tracker, capture, snapshotter, repository, gate, permission manager.
- **WHY comments:** session token and committed-switch queue (`SwitcherViewModel`), cache generations (`ThumbnailRepository`, `WindowCapture`), AX timeout and its retry until trusted (`AccessibilityService`, `WindowTracker`), tracker worker/main split and generation check, private SPI `_AXUIElementGetWindow`, token-based observer removal (Q5), test-host detection (`main.swift`, `AppEnvironment`), why the tap callback stays tiny, why `.optionOnScreenOnly` hides other Spaces, why the click ends the hotkey session first, the weak Screen Recording heuristic in Settings.

## Verification

- Comment-only gate: `git diff -U0 -- AltTab/AltTab | grep '^[+-]' | grep -vE '^(\+\+\+|---)' | grep -vE '^[+-]\s*(///|//|$)'` prints nothing; numstat 303 added, 0 deleted.
- `make lint`: 0 violations in 23 files. `make test`: 200 tests, 0 failures, TEST SUCCEEDED. `make build` (Release, warnings as errors): succeeded.

## Deviations

- Brief said DOCS-02/03; the docstring and rationale-comment requirements are DOCS-05 and DOCS-06 (REQUIREMENTS.md), updated accordingly.
- Private members got comments only where the reason is non-obvious; plain private helpers were left alone.
- Several comments initially landed between an existing doc comment and its declaration; they were merged into the doc block so Xcode quick help keeps the whole text.
