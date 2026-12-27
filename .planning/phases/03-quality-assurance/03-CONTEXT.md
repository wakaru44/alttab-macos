# Phase 3: Quality Assurance - Context

**Gathered:** 2026-04-16
**Status:** Ready for planning

<domain>
## Phase Boundary

Achieve zero defects, zero violations, and fix all known bugs. Add SwiftLint configuration and fix all violations. Fix window enumeration filtering bug (68% rejection rate). Eliminate expensive SCShareableContent permission polling. Remove unsafe force unwraps. Configure static analysis. Resolve all known bugs from CONCERNS.md.

</domain>

<decisions>
## Implementation Decisions

### SwiftLint Configuration (QA-01, QA-02)
- **D-01:** Use SwiftLint default rules as baseline — no custom rules initially
- **D-02:** Add `.swiftlint.yml` at project root with excluded paths: build dirs, test mocks, generated code
- **D-03:** Fix all violations in a single pass — zero warnings target
- **D-04:** Enable `force_cast`, `force_try`, `force_unwrapping` rules (align with QA-06)
- **D-05:** Line length: 120 characters (warning), 200 characters (error) — pragmatic for AppKit code

### Window Filtering Fix (QA-04)
- **D-06:** Fix in `WindowEnumerationService.swift` (refactored location, not old WindowModel)
- **D-07:** Keep `layer == 0` filter but add documented exceptions for known valid non-zero layers
- **D-08:** Keep `width > 0 && height > 0` filter — zero-size windows are genuinely invalid
- **D-09:** Relax `onScreen` filter — include minimized windows (they're valid, just lower MRU priority)
- **D-10:** Add debug logging for filtered-out windows to aid future debugging
- **D-11:** Verify fix with existing unit tests from Phase 2 + add new edge case tests

### Permission Polling Elimination (QA-05)
- **D-12:** Remove `SCShareableContent.current` polling timer from `SettingsWindow.swift`
- **D-13:** Check Screen Recording permission only on user action (opening Settings, toggling permission)
- **D-14:** Cache permission result optimistically — assume granted if app appears in System Settings
- **D-15:** Add manual "Refresh" button in Settings window for user-triggered re-check
- **D-16:** Keep single `SCShareableContent.current` call in `WindowCapture.swift` for actual capture (acceptable one-time cost)

### Force Unwrap Policy (QA-06)
- **D-17:** Replace all force unwraps with `guard let` / `if let` patterns
- **D-18:** Exceptions allowed ONLY for: IBOutlets (standard AppKit pattern) and `@_silgen_name` SPI bridge (proven safe, no alternative)
- **D-19:** Each exception must have inline `// Force unwrap safe: [reason]` comment
- **D-20:** SwiftLint `force_unwrapping` rule enforces this going forward

### Static Analysis (QA-03)
- **D-21:** Enable all Xcode static analyzer warnings in build settings
- **D-22:** Treat warnings as errors in Release configuration
- **D-23:** Focus on: memory leaks, null dereference, dead store, unreachable code

### Vulnerability Scanning (QA-07)
- **D-24:** Defer Dependabot/CodeQL to Phase 5 (Build & CI/CD) — zero external dependencies means minimal attack surface now
- **D-25:** SwiftLint security rules (force_cast, force_try) cover the code-level concerns in this phase

### Bug Resolution (QA-08)
- **D-26:** Address all CONCERNS.md items P1-P2: permission polling (P1), window filtering (P2), hotkey state machine fragility (P2)
- **D-27:** TCC permission hell (P1) — out of scope for code changes (requires Developer ID certificate, which is a build/signing concern for Phase 5)
- **D-28:** Hotkey state machine — add explicit synchronization via serial DispatchQueue for thread safety

### Claude's Discretion
- Exact SwiftLint rule customizations beyond the defaults
- Order of file-by-file lint fix pass
- Specific debug logging format for window filtering
- Static analyzer warning categories to prioritize

</decisions>

<canonical_refs>
## Canonical References

**Downstream agents MUST read these before planning or implementing.**

### Requirements
- `.planning/REQUIREMENTS.md` §Quality Assurance — QA-01 through QA-08 define success criteria

### Known Issues
- `.planning/codebase/CONCERNS.md` — Full inventory of bugs, debt, and security considerations (items 1-15)

### Code to Fix
- `AltTab/AltTab/WindowEnumerationService.swift` — Window filtering logic (QA-04)
- `AltTab/AltTab/SettingsWindow.swift` — Permission polling timer (QA-05)
- `AltTab/AltTab/HotkeyManager.swift` — Fragile state machine, force unwraps (QA-06, QA-08)
- `AltTab/AltTab/WindowCapture.swift` — SCShareableContent usage (QA-05)
- `AltTab/AltTab/AppDelegate.swift` — Most force unwraps (13 occurrences)

### Existing Tests
- `AltTab/AltTabTests/` — Phase 2 test suite, use to verify fixes don't break existing behavior

</canonical_refs>

<code_context>
## Existing Code Insights

### Reusable Assets
- **Phase 2 test suite**: Unit + integration tests validate filtering, sorting, MRU — use as regression safety net
- **Mock implementations**: All 6 protocol mocks exist — can add targeted tests for bug fixes
- **Makefile `test` target**: `make test` runs full test suite via xcodebuild

### Established Patterns
- Constructor-based DI throughout — no globals to worry about during refactoring
- Protocol abstractions isolate system APIs — fixes to filtering logic are well-contained
- Closure-based async patterns — permission check refactoring stays within existing callback patterns

### Integration Points
- SwiftLint integrates via Makefile `lint` target (to be created)
- Static analysis configured in `.xcodeproj` build settings
- Window filtering fix contained to `WindowEnumerationService` (clean boundary from Phase 1 refactor)
- Permission polling fix contained to `SettingsWindow` + `WindowCapture`

</code_context>

<specifics>
## Specific Ideas

- Permission polling fix is highest-impact lowest-effort win — eliminates 60% CPU usage
- Window filtering fix should be incremental: relax one filter at a time, verify with tests
- Force unwrap scan: `AppDelegate.swift` has 13 occurrences — biggest single file to clean up
- Hotkey state machine thread safety: wrap state transitions in serial DispatchQueue

</specifics>

<deferred>
## Deferred Ideas

### Phase 5 (Build & CI/CD)
- Dependabot/CodeQL vulnerability scanning (QA-07 partial — deferred since zero external deps)
- SwiftLint CI integration (run lint on every push)
- Developer ID certificate signing (solves TCC permission hell)

### Future Consideration
- Full async/await migration (mixed concurrency models — CONCERNS.md item 15)
- Crash reporting infrastructure (CONCERNS.md item 10)

</deferred>

---

*Phase: 03-quality-assurance*
*Context gathered: 2026-04-16*
