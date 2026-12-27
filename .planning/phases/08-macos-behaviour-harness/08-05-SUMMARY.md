---
phase: 08-macos-behaviour-harness
plan: 05
subsystem: concurrency (Swift 6 app target), sanitizers, remote-token finding
tags: [swift6, strict-concurrency, sendable, mainactor, tsan, asan, canary]
dependency_graph:
  requires: [08-04]
  provides: [Swift 6 app target, QueueHandOff boundary, make sanitize, HelperWindowProcess]
key_files:
  created:
    - AltTab/AltTab/QueueHandOff.swift (the one documented queue hand-off; Timer/NotificationCenter helpers)
    - AltTab/AltTabTests/Helpers/HelperWindowProcess.swift (separate process with one window)
  modified:
    - AltTab/AltTab.xcodeproj/project.pbxproj (app target: SWIFT_VERSION 6.0, SWIFT_STRICT_CONCURRENCY complete)
    - AltTab/AltTab/{AppDelegate,PreferencesMenu,SwitcherPanel,TraceSession,HotkeyManager,PermissionManager,
      AccessibilityGate,Scheduling,WindowFacts,WindowTracker,WindowCapture,WindowSnapshotter,SystemWindowControl,
      SwitcherViewModel,WindowDiagnostics,DebugEventLog,PrivateWindowAPI,SettingsWindow}.swift
    - AltTab/AltTabTests/Services/WindowSwitcherTests.swift (remote-token test probes the helper)
    - AltTab/AltTabTests/Canaries/{CanaryTests.swift,README.md}, CanaryExpectations/macos-26.json (A5)
    - Makefile (sanitize)
metrics:
  app target: Swift 6 mode, 0 warnings (Debug and Release)
  tests: 339 XCTest (13 skipped: 12 canaries + 1 as before), 30 Swift Testing, 0 failures; coverage 78.53%
  lint 0, analyze green, release-symbols clean
  make sanitize on this Mac: both sanitizer runtimes unavailable (toolchain/OS), stated, exits non-zero
---

# 08-05 Summary: Swift 6 for the app, make sanitize, remote-token finding settled

## Result

1. **The 08-04 finding is settled: discovery works for other apps.**
   - The 07-12 unit test (now `testRemoteTokenDiscovery_findsAWindowOfAnotherProcess`) and canary A5 probe a
     separate helper process: `osascript` + JXA with one NSWindow.
   - On a trusted host, discovery finds the helper's window in 10 of 10 runs, once a plain AX read has reached the
     just-launched app. Without that first read it found 0 elements; the helper does that read before probing.
   - The own-process result (0 elements; AX to self is answered in-process) is recorded in macos-26.json as an
     observed fact: `ownProcessElements: 0`.
   - **Still open:** the other-Space half of A5 skips. Neither the test host nor the helper could put the helper's
     window on another Space via `SLSMoveWindowsToManagedSpace` (A1 moves the test host's own window fine).
2. **The app target builds in Swift 6 language mode with complete concurrency checking and 0 warnings**, in Debug
   and Release. This took the 69 warnings of the first complete-checking build, done in one session (well under
   the 2-day bar, founder answer 6). The test target stays Swift 5; it has 11 warnings: 2 from before, plus 9 where
   the overlap tests share a `WindowCapture` across tasks on purpose.
3. **`make sanitize` exists, local only, and works.** On this Mac it reports that **neither sanitizer can run**: an
   empty C program built with `-fsanitize=thread` segfaults inside the TSan runtime's startup
   (`__tsan::InitializePlatform` → `dyld_shared_cache_iterate_text`), and one built with
   `-fsanitize=address,undefined` hangs. That is macOS 26.7.3 with Xcode 26.2, before any AltTab code runs. The
   target probes both runtimes first, says so plainly, and exits non-zero, so it never reports a false green.

## How strict concurrency was met (founder answer 6: Sendable wrappers with reasons)

- **`@MainActor` on UI:** `AppDelegate`, `PreferencesMenu`, `TraceSession.saveInteractively`. `SwitcherPanel`
  conforms with `@preconcurrency SwitcherViewing`: Swift checks at run time that the controller calls it on main,
  and the controller and hotkey path stay unannotated.
- **Sendable only where true, each with its reason:**
  - `DispatchScheduler` is stateless (plain `Sendable`).
  - `EvidenceClock` and `HangWatchdog` keep their state behind a lock (`@unchecked Sendable`, reason written).
  - `nonisolated(unsafe)` for a thread-safe formatter, a set-once sink, a main-only cache and a constant pointer,
    each commented.
  - `kAXTrustedCheckOptionPrompt`, a C global `var`, is replaced by its documented string value.
- **One documented boundary, `QueueHandOff`:** AltTab's model is thread confinement on serial queues, with work
  moving as closures. The compiler cannot see that confinement. So the hand-off at
  `DispatchQueue`/`Timer`/`NotificationCenter`/`Task` is the single place a closure is declared Sendable without
  proof. That is exactly the claim a TSan run checks; see "Open" below.
- **Behaviour is unchanged:** the same queues, timers and observers. The full suite passed on the Swift 6 build,
  including the runtime isolation checks Swift 6 adds.

## Evidence

| Criterion | Check | Result |
|---|---|---|
| Discovery finds another process's window | unit test on the signed (trusted) host, `-test-iterations 10` | 10/10 |
| Canary A5 with the helper | `make canary` | found on the current Space: true; other-Space part skipped with its reason; 6 pass, 6 skip, 0 fail |
| Strict checking, warnings first | app build with `SWIFT_STRICT_CONCURRENCY=complete` (Swift 5) | 69 warnings, then 0 |
| Swift 6 mode, 0 warnings | app target `SWIFT_VERSION = 6.0`; Debug build-for-testing and Release build | 0 app warnings |
| Behaviour unchanged | `make analyze test-coverage coverage-check` | ANALYZE SUCCEEDED; 339 XCTest, 30 Swift Testing, 0 failures; 78.53 % |
| Release clean of trace code | `make release-symbols` on a scratch Release build | clean |
| `make sanitize` local, never false green | run on this Mac; probes reproduced by hand (`xcrun clang -fsanitize=thread`: rc 139; `address,undefined`: hangs, killed at 20 s) | both "UNAVAILABLE … macOS 26.7.3 with Xcode 26.2", exit 1; no CI job |

## Known issue (foreman decision, 2026-12-27)

Sanitizer runtimes are broken on macOS 26.7.3 with Xcode 26.2. `make sanitize` keeps its toolchain detection and
clear message. Retry it after the next Xcode update. Until then the release gate "make sanitize" is red by
design.

## Open (for the founder and foreman)

1. **No sanitizer has run on AltTab yet.** The TSan claim behind `QueueHandOff` is unverified until a toolchain
   whose sanitizer runtimes start on macOS 26.7.3: a newer Xcode, or a Mac on another macOS. `make sanitize` is
   ready and needs no change; it will run the suite once the probes pass. Before a release, this is a required
   gate that currently cannot pass (founder answer 9).
2. **07-12 #1 (lane overlap) remains covered by reducer tests only**, until TSan can run.
3. **A5's other-Space half** needs a way to put another process's window on another Space: for example, a helper
   built as a real app that calls the SPI itself in Swift, or a manual step in the disruptive run.
4. **Test target in Swift 6** would mean reworking the overlap tests' shared `WindowCapture`. Not done; it is not
   production code.
