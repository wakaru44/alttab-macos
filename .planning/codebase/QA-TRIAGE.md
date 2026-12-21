# qa-triage REPORT

STATUS: done. No code/tests/git state touched. Only this file written.

VERIFY: issues in qa_report.md = **10** (`grep -c '^### \*\*'`, numbered 1-10). Rows in table below = **10** (+ 4 extra findings X1-X4 not in report). Match.

Paths relative to `AltTab/AltTabTests/` unless noted. Prod = `AltTab/AltTab/`.

## 1. Dating qa_report.md

- Untracked, never committed. mtime = birth = **2026-04-08 00:42:49** (local). Author unknown (no git author; no planning doc references it except the foreman pickup note). Style = LLM review (emoji headers, "Proof:" blocks).
- Written ~3.5h after the Phase 02 test commits (2026-04-07 20:45–21:05, 86f7967..2273e9a) and **8 days before** Phase 03 changes (2026-04-16): 753e377 (self-filter -> PID only), 9656a57 (added orphan root-level test file), d97efaf/5543e7e (xcodeproj).
- Evidence the report is stale in one place: issue 3 quotes `WindowEnumerationService.swift:59` as `windows.removeAll { $0.ownerName == "AltTab" || $0.ownerPID == selfPID }`. That line existed only until 753e377 (2026-04-16, `git log -S'ownerName == "AltTab"'` = 8e47b11 add, 753e377 remove). Today it is `windows.removeAll { $0.ownerPID == selfPID }` at Prod `WindowEnumerationService.swift:58`.
- Test files cited at lines in the report match current line numbers (test files unchanged since 2273e9a except the orphan add).

## 2. Duplicate-name check (task 1 note)

- `testEnumerateWindows_visibleBeforeMinimized` appears twice **inside the report** only: once as current code (issue 4 "claim"), once as the proposed replacement. Not a real duplicate. Scan of all `*Tests.swift` for repeated `func test…` within a file: **none**.
- **Real hazard found (X1):** two files declare `final class WindowEnumerationServiceTests`: `Services/WindowEnumerationServiceTests.swift` (74 lines, the one in project.pbxproj: group Services -> TESTFILE0003, `project.pbxproj:212,364`) and `WindowEnumerationServiceTests.swift` at the test root (101 lines, added 9656a57, **not in pbxproj**, so not compiled today). Adding it to the target = redeclaration compile error. Makefile test = `xcodebuild test -project AltTab.xcodeproj -scheme AltTab` (Makefile:29), so only pbxproj files build.
- Also: pbxproj `AltTabTests` group (`pbxproj:219-231`) lists Services, Integration, Mocks, Helpers, ViewModels, SanityTests; root file is orphaned on disk.

## 3. Triage table

Verdicts: OPEN = still valid; PARTIAL = claim valid but report's cited code/fix is wrong; INVALID = claim wrong. None are FIXED: no commit after 2273e9a touched the cited test lines (`git log -- AltTabTests` shows only 9656a57, which added a new file).

| # | Report claim | Current location | Verdict | Evidence |
|---|---|---|---|---|
| 1 | Tautology assertion | `Integration/EnumerationPipelineTests.swift:61` | **OPEN** | `XCTAssertEqual(viewModel.selectedIndex, viewModel.selectedIndex % windowCount)`; selectedIndex < count always (Prod `SwitcherViewModel.swift:51`). Report's fix is right: after `activate()` index = `min(1,count-1)` (`SwitcherViewModel.swift:38`), `count` cycles -> `count>1 ? 1 : 0`. |
| 2 | Silent skip when no windows | `Integration/EnumerationPipelineTests.swift:50-53` | **OPEN** | `guard !viewModel.windows.isEmpty else { return }`. Uses real `WindowEnumerationService` (line 37) so window set depends on host. Fix = use `MockWindowEnumerator` (`Mocks/MockWindowEnumerator.swift`, exists) + `WindowInfoFactory.makeList`, delete guard. Test-only. |
| 3 | Self-filter tests hit real system | `Services/WindowEnumerationServiceTests.swift:18-27` | **PARTIAL (OPEN)** | Weak-test claim valid: both call real `enumerateWindows()` (CGWindowList is hardcoded, Prod `WindowEnumerationService.swift:20`). Report's code citation is stale (see §1). Worse: `testEnumerateWindows_excludesSelf` (line 18-21) asserts `ownerName != "AltTab"` but prod no longer filters by name -> can **fail** if the real AltTab app is running while tests run (X2). Report's proposed fix (`mockAccessibility.stubbedAXWindows[999]`) cannot work: AX stubs only feed the minimized path, and `NSWorkspace.runningApplications` is real, and own PID is filtered. **Needs prod change.** |
| 4 | visibleBeforeMinimized non-deterministic | `Services/WindowEnumerationServiceTests.swift:31-40` | **PARTIAL (OPEN)** | Conditional assert, passes vacuously when no minimized window (lines 34-39). Claim valid. Report's replacement uses `mockEnumerator.stubbedWindows` fed to `service`, but `service` is the real `WindowEnumerationService` (setUp line 13), so the mock is never read: fix as written is wrong. Sort is inline (Prod `WindowEnumerationService.swift:63-68`), untestable without a seam. **Needs prod change.** |
| 5 | Test admits it doesn't test | `Integration/WindowTrackingIntegrationTests.swift:46-75` | **OPEN** | Body only calls `startTracking()` and stubs mock; no assertion. `handleFocusedWindowChanged` still `fileprivate` (Prod `WindowTracker.swift:121`). Actual testable path without prod change: `didActivateApplication` handler (Prod `WindowTracker.swift:34-45`) -> `promoteAppFocusedWindow` -> `mruTracker.promoteToFront`. Post to `NSWorkspace.shared.notificationCenter` with `userInfo[NSWorkspace.applicationUserInfoKey] = NSRunningApplication.current`, stub `stubbedFocusedWindow[ownPID]` + `stubWindowID`, spin runloop (observer queue is `.main`), assert `mockMRU.promoteToFrontCalls == [id]` (spy exists, `Mocks/MockMRUTracker.swift:6`). Report's suggested prod change (make method internal) is optional, only needed for the AX-callback path. |
| 6 | Wrong notification center | `Integration/WindowTrackingIntegrationTests.swift:84` | **OPEN** | `NotificationCenter.default.post(...)`; prod observes `NSWorkspace.shared.notificationCenter` (Prod `WindowTracker.swift:35,56,29`). Post never reaches the handler. Also name `..._observesWorkspaceNotifications` overstated, no assertion. Fix per report (rename + correct center) plus ideally assert something (e.g. terminate with `NSRunningApplication.current` and check `axObservers`/no promote). Test-only. |
| 7 | Overwrite test can't fail | `Services/ThumbnailRepositoryTests.swift:32-40` | **OPEN** | Only `XCTAssertNotNil` (line 38). Prod `ThumbnailRepository.swift:5` `private let cache = NSCache()`, no injectable init. Report's fix needs prod change, but it's **not needed**: default NSCache has no count/cost limit (only memory-pressure eviction), so `XCTAssertEqual(repo.thumbnail(for: 1)?.size.width, 20)` is deterministic enough. Do test-only; prod change optional. |
| 8 | Async callback not verified | `ViewModels/SwitcherViewModelTests.swift:66-70` | **PARTIAL (OPEN)** | Test only checks `captureCallCount == 1` (line 69). But report's premise "doesn't wait" is off: `MockThumbnailCapture.captureThumbnails` calls completion **synchronously** (`Mocks/MockThumbnailCapture.swift:9-13`), only the `onUpdate` hop is `DispatchQueue.main.async` (Prod `SwitcherViewModel.swift:45`). Report's `mockCapture.triggerCallback(with:)` does not exist; the mock has `stubbedResult` (no VM test uses it, grep confirms). Fix: set `mockCapture.stubbedResult` to windows with thumbnails/other titles, assert `viewModel.windows` replaced; add expectation for async `onUpdate`; add test that completion after `cancel()` is ignored (needs a deferred-completion mock = mock change). Test/mock-only. |
| 9 | Activator tests only check "called" | `Services/WindowActivatorTests.swift:19-50` | **PARTIAL (OPEN)** | Booleans only (`raiseWindowCalled`, `setMainWindowCalled`, `setMinimizedCalls` contains `value==false`, which ignores the element). Report's example "wrong PID" bug would actually fail these tests (mock returns `[]` for unstubbed pid, so raise never called); the "grab first window" bug **would** pass because prod itself has a last-resort first-window fallback (Prod `WindowActivator.swift:63-67`). Report's fix uses `raiseWindowCalls`, which doesn't exist: needs mock change (`Mocks/MockAccessibilityService.swift:15-16` store arrays of elements). Test/mock-only. Order check (unminimize before raise) needs an ordered call log in the mock. Also `NSRunningApplication(processIdentifier:)` guard (Prod `WindowActivator.swift:13`) makes tests depend on own PID. |
| 10 | MRU ordering non-deterministic | `Services/MRUTrackerTests.swift:73-79` | **INVALID** (claim) / LOW hardening | `promoteToFront` inserts at index 0 (Prod `MRUTracker.swift:13-16`), so `orderedIDs().first == 99993` regardless of the CGWindowList seed (`MRUTracker.swift:7-8,31-45`, which only fills the tail). The test is deterministic; the "100 windows" proof is wrong. Real, minor point: it checks only `.first`. Optional: `tracker.prune(validIDs: [])` then promote 3 ids and assert full `[99993,99992,99991]` (prune with empty set clears seed, `MRUTracker.swift:22-27`). Similar seed-dependence is harmless in the other MRU tests. |

Report-internal inconsistencies (cosmetic): header groups 1-6 as Critical but its summary table lists 5 critical rows and omits issue 4 (it is folded into row "WindowEnumerationServiceTests:18-27"); "Recommended Fixes" has 8 items, none for 4 and 10 separately.

## 4. Extra findings (not in report)

- **X1** orphan duplicate class `WindowEnumerationServiceTests.swift` (root) not in pbxproj; see §2. Decide: delete it or merge its good tests (PID-only guard source check, line 76-92 is a brittle path-walking test that silently returns) into the Services file. Recommend: move `testSelfWindowsFilteredByPID` into Services file, drop the source-grep test (silently skips, `guard ... else { return }` at root:87 is the same anti-pattern as issue 2), delete root file and its private mocks.
- **X2** `Services/WindowEnumerationServiceTests.swift:18-21` stale vs prod (name filter removed 753e377); can fail when real AltTab.app runs. Fix: delete this test (covered by PID test) or rewrite via seam.
- **X3** `Integration/EnumerationPipelineTests.swift:28` asserts `onUpdate` fired after `activate()` on **real** windows: fails on a host with zero windows (`activate()` returns early, `SwitcherViewModel.swift:37`), and line 31 asserts `ownerName != "AltTab"` (stale as X2). Switch to `MockWindowEnumerator` (same fix as issue 2).
- **X4** `Services/WindowEnumerationServiceTests.swift:44-47,49-55,59-67,69-73` all run against the real system (non-hermetic); `:52` `if let` makes the prune-ID check vacuous if no call. Fold into seam work below.

## 5. Fix plan, grouped by file (one writer per file), severity order

Severity: C = critical (test can't fail / vacuous), M = medium, L = low.

### A. Test-only changes (no prod change)

1. `Integration/EnumerationPipelineTests.swift` (C: #1, #2, X3). Replace real enumerator in `testFullPipeline_cycleAndConfirm` and `_enumerateToPresent` with `MockWindowEnumerator` stubbed via `WindowInfoFactory.makeList(count: 3)`. Remove guard (50-53). Line 61 -> `XCTAssertEqual(viewModel.selectedIndex, windowCount > 1 ? 1 : 0)` (with 3 windows: 1). Assert `confirm()` calls `mockMRU.promoteToFrontCalls == [windows[1].windowID]` as bonus. Drop line 31 name assertion or keep with mock names.
2. `Integration/WindowTrackingIntegrationTests.swift` (C: #6, #5). #6: post to `NSWorkspace.shared.notificationCenter`, rename `testStartTracking_handlesTerminateWithoutUserInfo_doesNotCrash`. #5: rewrite as `testActivationNotification_promotesFocusedWindowInMRU` via NSRunningApplication.current + XCTestExpectation/RunLoop spin, assert `mockMRU.promoteToFrontCalls`. Delete the dead comment block (47-56, 67-74). Add a second test: notification without userInfo -> `promoteToFrontCalls.isEmpty`.
3. `Services/ThumbnailRepositoryTests.swift` (M: #7). Assert `retrieved?.size.width == 20` (and `!==` img1). No prod change.
4. `ViewModels/SwitcherViewModelTests.swift` (M: #8). Rename/keep `testActivate_startsThumbnailCapture`; add `testActivate_thumbnailCompletion_replacesWindows` using `stubbedResult`; async `onUpdate` expectation. Cancel-before-completion test needs mock tweak (see 6).
5. `Services/WindowActivatorTests.swift` (M: #9). Assert element identity via `CFEqual` against recorded elements; add test where window ID mismatches and title fallback is used; add test "minimized: setMinimized(false) before raise" via ordered log. Needs mock change (6).
6. `Mocks/MockAccessibilityService.swift` + `Mocks/MockThumbnailCapture.swift` (support for 4, 5). Add `raiseWindowCalls: [AXUIElement]`, `setMainWindowCalls`, ordered `callLog: [String]`; keep existing booleans to avoid breaking others (derive them). For capture mock add `deferCompletion` + `fireCompletion()`. Mocks are owned by one writer; do before 4 and 5.
7. `Services/MRUTrackerTests.swift` (L: #10). Optional: clear seed with `prune(validIDs: [])` in `testOrderedIDs_reflectsPromotionOrder` and assert full array. Verdict INVALID for correctness; do last or skip.
8. Orphan root `WindowEnumerationServiceTests.swift` (X1): move PID test into Services file, then delete root file (file removal = needs git later; the later lane must `git rm`).

### B. Needs production-code change (separate)

1. `Prod WindowEnumerationService.swift` (C: #3, #4, X2, X4). Introduce a seam so tests can feed windows: either (a) inject a window-list provider (`protocol WindowListProviding { func onScreenWindowInfo() -> [[String: Any]]; func runningRegularApps() -> [(pid_t, String?)] }`, defaults to CGWindowList/NSWorkspace) into `init`, or (b) extract sort + self-filter into internal pure funcs (`static func sorted(_:mruOrder:)`, `removingOwn(_:pid:)`). (b) is the smaller change (~10 lines) and covers #3 (self PID filter) and #4 (visible before minimized); (a) also covers layer/bounds filtering. Recommend (b) first. Then rewrite `Services/WindowEnumerationServiceTests.swift` tests 18-40 to call the pure funcs with `WindowInfoFactory` data, delete the real-system `excludesSelf` name test.
2. `Prod WindowTracker.swift:121` (optional, #5): make `handleFocusedWindowChanged` internal, to test the AXObserver callback path directly; not required if A.2 is accepted.
3. `Prod ThumbnailRepository.swift:5` (optional, #7): `init(cache:)` injection; not required (see row 7).

Order: A.6 -> A.1..A.5 in parallel (one writer per file) -> B.1 + its test file -> A.8 cleanup -> A.7 optional.

## 6. Commands actually run (all read-only)

- `wc -l / cat qa_report.md; stat -f ... qa_report.md` -> 438 lines (wc), mtime/birth 2026-04-08 00:42:49.
- `git log --format=... -- AltTabTests` -> only 8 commits, last 9656a57 (2026-04-16).
- `git log -S'ownerName == "AltTab"' -- AltTab/WindowEnumerationService.swift` -> 753e377 (removed 2026-04-16), 8e47b11 (added).
- `grep -c '^### \*\*' qa_report.md` -> 10.
- dup scan: `grep -ho 'func test…' | sort | uniq -d` per test file -> no output (no duplicates).
- `sed`/`grep` on `AltTab.xcodeproj/project.pbxproj` -> root `WindowEnumerationServiceTests.swift` not referenced; Services one is.
- Read all test files, mocks, and Prod files for WindowEnumerationService, MRUTracker, ThumbnailRepository, WindowActivator, SwitcherViewModel, WindowTracker. codegraph hook output was used for WindowTracker context; direct reads for the rest. No build/xcodebuild/swiftlint/app run.

## 7. Deviations

- cwd drifted into subfolders during reads (harness env note), no impact. `git log --diff-filter` output formatting odd (rtk-filtered) but data consistent.
- Did not use codegraph MCP explicitly beyond the auto-injected hook context (files were small, read directly).
- Could not prove runtime claims (e.g. X2 failure when AltTab app runs; NSCache never evicting by default) without running tests; flagged as reasoning, not observed.

## 8. Offered commit message (do not commit)

```
docs(planning): triage qa_report.md test-suite review

10 issues: 5 open, 4 partially valid (stale prod cite / wrong proposed fix),
1 invalid (MRU ordering is deterministic), 0 fixed. Fix plan grouped by test
file; 1 prod seam needed in WindowEnumerationService.
```
