# AltTab for macOS - Production Grade Refactor

## What This Is

A Windows-style window switcher for macOS that is being transformed from a working prototype into production-grade software. AltTab provides keyboard-driven window switching with thumbnail previews, MRU ordering, and system permissions management. This project refactors the existing codebase to achieve professional quality standards: clean architecture, comprehensive testing, complete documentation, and automated quality assurance.

## Core Value

Reliable window switching powered by maintainable, testable, well-documented code that can evolve confidently without breaking.

## Requirements

### Validated

These capabilities already exist in the codebase and must be preserved:

- ✓ Hotkey-based window switching (Option+Tab) — existing
- ✓ Window enumeration with thumbnail capture — existing
- ✓ MRU (Most Recently Used) ordering — existing (bug fixed)
- ✓ Settings window for permissions management — existing
- ✓ Menu bar integration with SF Symbols icon — existing
- ✓ Thumbnail caching for performance — existing
- ✓ Graceful degradation when Screen Recording denied — existing

### Active

Quality improvements and infrastructure to achieve production grade:

**Architecture & Code Quality:**
- [x] Clean architecture with SOLID principles (Lightweight MVVM + Protocol Abstractions) — Validated in Phase 1: Architecture Foundation (gaps remain: concrete `WindowActivator` seam, no hotkey seam; see ARCH-REVIEW A1-A4)
- [x] Protocol-based system API abstractions (6 protocols in `Protocols.swift`) — Validated in Phase 1
- [x] Dependency injection via constructor injection (`AppDelegate` is the composition root) — Validated in Phase 1
- [x] Clear separation of concerns (Views → ViewModels → Services) — Validated in Phase 1 (the view-to-VM binding still lives in `AppDelegate`)
- [ ] Declarative, functional style where appropriate
- [x] Repository pattern for thumbnail caching (`ThumbnailRepository`) — Validated in Phase 1

**Testing:**
- [x] 60% test coverage (unit + integration) — Validated in Phase 6: 157 tests, app line coverage 69.25%, gate enforced by `make coverage-check` and CI
- [x] Unit tests for all ViewModels and business logic — Validated in Phase 2: Testing Infrastructure
- [x] Integration tests with mocked system APIs — Validated in Phase 2: Testing Infrastructure
- [x] Test infrastructure and test targets in Xcode — Validated in Phase 2: Testing Infrastructure

**Documentation:**
- [x] C4 architecture diagrams (Context, Container, Component) in Structurizr DSL — Validated in Phase 4 plan 04-01
- [ ] Complete docstrings for all public APIs (Phase 4 plan 04-02, after code lanes merge)
- [ ] Rationale comments explaining WHY for complex logic (Phase 4 plan 04-02)
- [x] Architecture documentation in `.planning/architecture/` — Validated in Phase 4 plan 04-01

**Quality Assurance:**
- [x] SwiftLint configuration and all violations fixed — Validated in Phase 3: Quality Assurance
- [x] Static analysis integrated — Validated in Phase 3: Quality Assurance
- [ ] Vulnerability scanning configured (deferred to Phase 5 per D-24)
- [x] Phase 3 P1/P2 bugs fixed — Validated in Phase 3. Not zero defects: the architecture review (2026-12-21) found more (dead click-to-switch, stale thumbnails), mostly fixed in Phase 6; see `.planning/codebase/CONCERNS.md`

**Build & CI/CD:**
- [x] Separate Debug and Release build configurations — Phase 5 (05-01)
- [x] GitHub Actions CI pipeline — Phase 5 (05-01, `fe78c3a`)
- [x] Automated tests on every commit — Phase 5 (05-01); the 60% coverage gate passes (69.25%)
- [x] Linting and static analysis in CI — Phase 5 (05-01)

**Assets:**
- [x] Proper app icon for bundle/App Store (512x512 + all sizes) — `abd05f7`
- [x] Icon source: hand-written SVG (`icon_base.svg`) instead of Gemini prompts — satisfied by alternative
- [x] Keep existing SF Symbols menu bar icon

### Out of Scope

- New features beyond existing capabilities — refactor only, no feature additions. Bug fixes for broken existing behaviour (click-to-switch, stale thumbnails) are in scope as Phase 6
- Backward compatibility concerns — brand new software, never deployed
- iOS/iPadOS versions — macOS only
- SwiftUI migration — stay with AppKit for now
- Sandboxing — requires too many entitlements that conflict with core functionality

## Context

**Existing Codebase:**
- 21 Swift source files in `AltTab/AltTab/`, plus an XCTest target with 157 tests
- Pure AppKit (no SwiftUI)
- macOS 14.0+ target (Sonoma/Sequoia)
- Zero external dependencies (only native frameworks)
- Ad-hoc signing for development (causes TCC permission issues)

**Architecture (as built, after Phase 1):**
- Lightweight MVVM with constructor injection; `AppDelegate` is the composition root
- 6 protocols isolate AX, enumeration, MRU, thumbnail capture and cache, and tracking
- `WindowModel.swift` now holds only the `WindowInfo` struct; the old god object was split into `WindowEnumerationService`, `MRUTracker`, `WindowTracker`, `AccessibilityService`
- Phase 6 added `HotkeyStateMachine`, `SwitcherController` (view/hotkey binding, click-to-switch) and a ScreenCaptureKit snapshotter behind `WindowSnapshotting`
- Remaining seams missing: concrete `WindowActivator`, services call CGWindowList and `NSRunningApplication` directly (ARCH-REVIEW A1, A4)
- No user preferences (no `UserDefaults`)

**Known Technical Debt:**
- Zero test coverage (resolved in Phase 2)
- No static analysis or linting (resolved in Phase 3)
- Documentation: C4 workspace and as-built docs done (Phase 4 plan 04-01); docstrings and rationale comments pending (04-02)
- Core-loop defects found by the architecture review (click-to-switch, thumbnail freshness, stale sessions, main-thread AX stalls): fixed in Phase 6, real-session UAT pending
- Window filtering too aggressive (resolved in Phase 3 — debug logging added, PID-only self-filter)
- Permission polling expensive (resolved in Phase 3 — timer removed, manual refresh button)
- Uses private SPI `_AXUIElementGetWindow` (risky but necessary)

**System Integration Challenges:**
- Requires Accessibility permission (mandatory)
- Requires Screen Recording permission (optional, for thumbnails)
- TCC (Transparency, Consent, and Control) issues with ad-hoc signing
- Must integrate with CGWindowList, AXUIElement, ScreenCaptureKit

**Development Philosophy:**
- Clean code principles
- Semantics over syntax
- Functional programming patterns (railroad programming for composability)
- Object-oriented design patterns where appropriate
- SOLID principles throughout
- Declarative over imperative
- Minimal imperative code (only within method implementations)

## Constraints

- **Timeline**: Couple of days (aggressive but focused scope)
- **Platform**: macOS 14.0+ only (Sonoma/Sequoia)
- **Language**: Swift 5.9+ with AppKit
- **Architecture**: Lightweight MVVM + Protocol Abstractions (decided)
- **Test Coverage**: 60-80% minimum acceptable range
- **No New Features**: Refactor and quality only, preserve existing functionality
- **No Framework Dependencies**: Pure native macOS frameworks only
- **Private API Dependency**: Must use `_AXUIElementGetWindow` SPI (no public alternative exists)

## Key Decisions

| Decision | Rationale | Outcome |
|----------|-----------|---------|
| Lightweight MVVM + Protocol Abstractions | Small app (~18 files) needs structure without overkill. MVVM enables testability. Protocol abstractions mock system APIs. | ✓ Implemented in Phase 1 |
| Skip Coordinator pattern | Only 2 windows (switcher + settings), navigation too simple to justify pattern | ✓ Held |
| Constructor-based DI | App size doesn't warrant DI framework. Constructor injection sufficient. | ✓ Implemented in Phase 1 |
| Repository pattern for caching | Abstracts NSCache, enables testing, allows future storage changes | ✓ Implemented (`ThumbnailRepository`); entries are refreshed on every open and evicted for closed windows (Phase 6) |
| Stay with AppKit | SwiftUI migration out of scope, AppKit works fine for utility app | ✓ Held |
| Keep private SPI `_AXUIElementGetWindow` | No public API alternative exists for mapping AXUIElement → CGWindowID | ✓ Held, accepted risk |
| Structurizr DSL in workspace.dsl | Compatible with Docker self-hosted option, C1-C3 diagrams only | ✓ Done (`.planning/architecture/workspace.dsl`, validated in Docker) |
| GitHub Actions for CI | Standard choice, native macOS runner support | ✓ Done in Phase 5; coverage gate passing at 69.25% |

---
*Last updated: 2026-12-21 after Phase 4 plan 04-01, test-fix (`fa58334`) and CI (`fe78c3a`): stale architecture claims corrected per ARCH-REVIEW §3*
