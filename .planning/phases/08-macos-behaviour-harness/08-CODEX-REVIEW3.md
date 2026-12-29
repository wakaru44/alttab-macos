# AltTab public-release code review

Reviewed branch `evolve` at `0d76968`.

**0 blockers, 8 major findings, 3 minor findings.** The most immediate correctness issues are a child Accessibility element becoming the switch target and older scans rolling back newer window state. The ordinary test suite also has a deterministic failure on supported macOS versions without a canary baseline.

## Major

### M1. Child AX notifications can still confirm a window

**Location.** `AltTab/AltTab/WindowTree.swift:52`, `AltTab/AltTab/WindowTree.swift:161`, `AltTab/AltTab/WindowFacts.swift:264`, `AltTab/AltTabTests/Services/WindowTreeTests.swift:248`.

**Failure scenario.** A scan admits a CG-only browser window. Before AX lists the window itself, a web-area title notification resolves to its parent CGWindowID. The `replacesElement: false` guard only protects a node that already holds an element. It promotes this candidate to `.confirmed(child)`, and it also creates a confirmed node from the child if the ID is new. The cached child passes the switcher's ID check at `AltTab/AltTab/WindowSwitcher.swift:238`, so activation can try to raise the child. Future deep scans treat the ID as confirmed and skip discovering it. The regression test first seeds the real element, so it only covers the replacement case.

**Suggested fix.** Resolve notifications to a verified window element at the facts boundary. Where only the parent CGWindowID is known, let the reducer refresh liveness without using the child as membership or window metadata. Test both a CG-only candidate and a previously unknown ID receiving the child notification first.

### M2. A delayed scan can put a closed window back after liveness removes it

**Location.** `AltTab/AltTab/WindowTracker.swift:136`, `AltTab/AltTab/WindowFacts.swift:165`, `AltTab/AltTab/WindowTree.swift:229`, `AltTab/AltTab/WindowTree.swift:329`.

**Failure scenario.** The AX worker samples CG while a candidate window exists, then waits on AX. The window closes, and the separate liveness queue returns a newer nonempty sample omitting the ID. The reducer removes the candidate without recording the negative evidence. Once the older scan arrives, its CG row can admit the same candidate again. This can leave a closed window selectable on the next open, which reads the store before requesting another liveness pass. A CG-only candidate has no cached AX element to match against `.elementDestroyed`.

**Suggested fix.** Record sampled negative evidence when a successful CG sample removes a known ID. Apply the same stamp comparison to both AX upserts and CG admission, preserving the ability to admit genuinely newer evidence. Add a held-scan regression using the independent worker and liveness executors.

### M3. Space placement can go backward when a slow scan finishes

**Location.** `AltTab/AltTab/WindowFacts.swift:85`, `AltTab/AltTab/WindowFacts.swift:164`, `AltTab/AltTab/WindowTracker.swift:132`, `AltTab/AltTab/WindowTree.swift:242`, `AltTab/AltTab/WindowTree.swift:272`.

**Failure scenario.** The tracker samples Space A before a lengthy AX sweep. After the user moves to Space B, opening the switcher applies a fresh Space B snapshot from the liveness lane. The original scan then finishes and installs Space A unconditionally. The next open can capture thumbnails for the wrong Space or show the wrong accessibility placement. The tracker generation stays the same throughout, and the CG liveness stamp protects a different field.

**Suggested fix.** Stamp Space observations at acquisition and route scan and liveness snapshots through one freshness check. Have reconciliation consult the newest accepted snapshot when applying AX facts and CG fallback. Test a late Space A scan after a newer Space B liveness response.

### M4. A private window-ID symbol can prevent the app from loading

**Location.** `AltTab/AltTab/WindowModel.swift:43`, `AltTab/AltTab/AccessibilityService.swift:70`, `AltTab/AltTab/PrivateWindowAPI.swift:6`.

**Failure scenario.** If macOS removes `_AXUIElementGetWindow`, the direct symbol reference has no availability check. The binary can fail at load or symbol binding before any of the dynamically resolved SPI fallbacks help. The symbol is declared in the presentation model, outside the adapter that owns the other private APIs.

**Suggested fix.** Resolve this symbol in `PrivateWindowAPI` and inject the optional mapping capability into the AX adapter. Keep the menu and an actionable compatibility status available if exact window identification is unavailable. Cover the missing-symbol path with an injected resolver.

### M5. Replay checks one switch input while executing another

**Location.** `AltTab/AltTabTests/Replay/ReplaySession.swift:169`, `AltTab/AltTabTests/Replay/Fixture.swift:168`, `AltTab/AltTabTests/Fixtures/08-07-stale-child-element/expect.json:15`.

**Failure scenario.** Replay samples the store's element for the fixture assertion, then invokes `switchTo` with the element and placement from the recorded request. A replayed store can hold the expected element while switch writes and outcome are still produced from a different one. The stale-child fixture can detect a reducer regression that overwrites the store, but it does not exercise the production handoff from the session's selected `WindowInfo` to the switcher. A regression changing which element or placement that handoff carries leaves its switch assertions green.

**Suggested fix.** For fixtures that exercise the handoff, replay selection through the production session seam and use the exact payload received by the switcher for the offered-element assertion. Retain a direct recorded-request mode for fixtures that isolate OS control behavior. Add a fixture where the recorded and offered elements differ and only one can complete the switch.

### M6. Standard tests require a machine-specific baseline on every macOS major

**Location.** `AltTab/AltTabTests/Canaries/CanaryContractTests.swift:10`, `AltTab/AltTabTests/Canaries/Canary.swift:30`, `AltTab/AltTabTests/CanaryExpectations/macos-26.json:2`, `README.md:3`.

**Failure scenario.** A contributor on macOS 14 or 15 runs the ordinary suite. The only shipped baseline is for macOS 26, so the loader correctly returns a fallback note and the non-opt-in test fails both its exact-match assertions. The failure is independent of the app's behavior and conflicts with the documented fallback and supported deployment target.

**Suggested fix.** Exercise exact lookup and fallback with explicit major numbers in the contract tests. Keep the running-version decision in the opt-in canary workflow and make the fallback visible in its result.

### M7. The AX timeout canary can pass without an AX request reaching a stopped app

**Location.** `AltTab/AltTabTests/Canaries/CanaryTests.swift:205`, `AltTab/AltTabTests/Canaries/CanaryTests.swift:217`, `AltTab/AltTabTests/CanaryExpectations/macos-26.json:54`.

**Failure scenario.** A10 stops `/bin/sleep`, which has no established GUI AX endpoint. The test discards the stop result, the timeout setter result and the result of the AX read. Any immediate error passes the upper bound. The canary could stay green if the timeout were ineffective for an unresponsive GUI app, the condition the tracker and switch rely on.

**Suggested fix.** Use the existing GUI helper and require a successful baseline AX read. Confirm the helper is stopped, check the timeout setter, and measure an AX read with the expected timeout result. Use an outer deadline so a regression reports failure and still cleans up the helper.

### M8. Debug writes real window titles to fixed paths in a shared temp directory

**Location.** `AltTab/AltTab/WindowDiagnostics.swift:9`, `AltTab/AltTab/WindowDiagnostics.swift:28`, `AltTab/AltTab/DebugEventLog.swift:49`, `AltTab/AltTab/WindowTracker.swift:297`.

**Failure scenario.** A contributor running the normal Debug app opens the switcher with private document or browser titles on screen. The store dump writes those titles verbatim to `/tmp/alttab-store.json`, and the tracker can append rejected CG window titles to `/tmp/alttab-events.log`. Neither writer specifies owner-only file permissions. File readability depends on creation permissions and existing file state, and the fixed names collide across local users. The redacted trace does not cover these parallel output paths.

**Suggested fix.** Put local diagnostics under a per-user, owner-only directory and redact window titles by default. Make raw-title diagnostics explicitly opt-in, with private file permissions and a bounded lifetime.

## Minor

### m1. Release still runs diagnostics-only WindowServer queries

**Location.** `AltTab/AltTab/WindowSwitcher.swift:101`, `AltTab/AltTab/WindowSwitcher.swift:214`, `AltTab/AltTab/SystemWindowControl.swift:120`, `AltTab/AltTab/WindowTracker.swift:274`, `AltTab/AltTab/DebugEventLog.swift:21`.

**Failure scenario.** Release log sinks discard their input, but the switch constructs the message after querying pointer and Space state, including extra SkyLight calls before verification. Tracker scans also do diagnostic-only before/after ordered reads, set diffs and rejection formatting. Those calls still execute even when nobody can receive the messages, adding work to switch verification and main-queue scan delivery.

**Suggested fix.** Gate the diagnostics at their call sites or inject lazy diagnostics that Release never evaluates. Keep action calls and verification reads outside that gate. Scope Release-symbol checks to include the debug-only paths whose exclusion matters.

### m2. The trace ring trims lines but retains every AX element it has ever seen

**Location.** `AltTab/AltTab/TraceEncoder.swift:14`, `AltTab/AltTab/TraceEncoder.swift:25`, `AltTab/AltTab/TraceRecorder.swift:167`.

**Failure scenario.** In a long-running Debug session, browser navigation and window churn supply new AX elements. The encoder retains each element for identity comparison for the life of the recorder, even when the element is gone from the tracker and every line mentioning it has aged out. Memory can keep growing after the line ring stabilizes.

**Suggested fix.** Tie element-token retention to live checkpoints and retained lines, or reset the token table on an explicit checkpoint epoch with defined replay semantics. Exercise churn over multiple trims and assert an identity-table bound.

### m3. The sanity test passes independently of app behavior

**Location.** `AltTab/AltTabTests/SanityTests.swift:5`.

**Failure scenario.** The test body only asserts `true`. It can appear as executed coverage when a test selection excludes the adjacent tests that actually verify XCTest host behavior.

**Suggested fix.** Remove the unconditional check or give it an explicit harness assertion. The existing `SanityAppEnvironmentTests` already verifies that the launched test host recognizes XCTest and skips application startup.

## Review notes

- The reducer, AX observer registrar, and system control adapter provide useful seams. The ordering findings occur where the AX worker and liveness lane deliver independent observations to the main queue. Lifecycle generations guard restarts. Observation timestamps are needed within a generation.
- The source and project settings gate the trace recorder, store dump, and `/tmp` event-log writer behind `DEBUG`. The app's Release file diagnostics use MetricKit under the current user's `Library/Logs/AltTab/metrickit`. No hard-coded personal home directories appeared in production sources.
- The tracked root `LICENSE` retains Sergio Farfan's MIT notice, and inherited headers identify the same author and licence. `PrivateWindowAPI.swift` and `WindowFocusEvent.swift` identify the separate GPL-3.0 project as technique credit and describe these files as an independent implementation. This checkout establishes the notices in the tree. External provenance was not verified.
- Static review used committed source and fixtures at `0d76968`. Runtime findings are source-derived scenarios. The AppKit tests and Release binary inspection were not run because the project requires native Xcode and no Docker build is available. The switch-path edits in the working tree were excluded.

## Re-review of fixes

Reviewed `0d76968..bdc1f0f`. **9 fixed, 2 partial, 0 not fixed. New findings: 0 blockers, 2 major, 3 minor.**

| Finding | Verdict | Evidence at `bdc1f0f` |
|---|---|---|
| M1 | Fixed | The adapter resolves a notification to a checked `AXWindow` when possible. A bare child fact can refresh an existing candidate but cannot confirm it or create a node. The tests cover the candidate and unknown-ID paths. `AltTab/AltTab/AccessibilityService.swift:79`, `AltTab/AltTab/WindowFacts.swift:276`, `AltTab/AltTab/WindowTree.swift:182`, `AltTab/AltTab/WindowTree.swift:197`, `AltTab/AltTabTests/Services/WindowTreeTests.swift:296`. |
| M2 | Fixed | The reducer remembers the newest successful CG sample and compares its stamp against both AX facts and CG admission. The tests cover a removed candidate, an ID the store never knew, and newer positive evidence. An absent ID in a failed or empty result still has no effect. `AltTab/AltTab/WindowTree.swift:94`, `AltTab/AltTab/WindowTree.swift:243`, `AltTab/AltTab/WindowTree.swift:346`, `AltTab/AltTabTests/Integration/WindowTrackerTests.swift:335`. |
| M3 | Partial | Stamps protect Space snapshots from out-of-order delivery when membership is known. A partial newer snapshot can omit a window and keep its last placement. An older scan then reaches the unconditional CG fallback for that ID. For example, the user opens back on Space B while the new membership query omits a B window. A late scan from Space A can still set that existing window to `.elsewhere` from its old CG row. Apply freshness to CG fallback for existing nodes and cover a newer snapshot with unknown membership. `AltTab/AltTab/WindowTree.swift:108`, `AltTab/AltTab/WindowTree.swift:257`, `AltTab/AltTab/WindowTree.swift:356`, `AltTab/AltTabTests/Integration/WindowTrackerTests.swift:359`. |
| M4 | Fixed | The model's direct symbol declaration is gone. The adapter resolves it with `dlsym`. A missing resolver yields CG-only admission and a compatibility menu item. The missing-resolver test explicitly covers an on-screen candidate. `AltTab/AltTab/PrivateWindowAPI.swift:24`, `AltTab/AltTab/WindowFacts.swift:270`, `AltTab/AltTab/AppDelegate.swift:128`, `AltTab/AltTabTests/Services/AccessibilityServiceTests.swift:47`, `Makefile:99`. |
| M5 | Partial | The new handoff fixture asserts the real view model's outgoing element and placement. Replay opens that view model at the recorded switch request. In the app, Option+Tab snapshots the list before the liveness callback, and confirm uses that snapshot. If a candidate gains an AX element while Option is held, replay gives the switcher the newly confirmed element while the app would send the candidate. A window removed by liveness during the hold can similarly be absent in replay while still selectable in the app. In session mode, retain the view model opened at `.switcherOpened` and use it at the matching request. Define a fallback for older traces without a recorded open. `AltTab/AltTabTests/Replay/ReplaySession.swift:171`, `AltTab/AltTabTests/Replay/ReplaySession.swift:215`, `AltTab/AltTabTests/Replay/ReplaySession.swift:245`, `AltTab/AltTab/SwitcherViewModel.swift:61`, `AltTab/AltTab/SwitcherViewModel.swift:110`, `AltTab/AltTabTests/Fixtures/08-11-handoff-own-element/expect.json:13`. |
| M6 | Fixed | The standard contract suite uses explicit fixture majors, and the live runner prints its fallback note. The public test suite's choice of baseline no longer depends on the host's macOS major. `AltTab/AltTabTests/Canaries/CanaryContractTests.swift:12`, `AltTab/AltTabTests/Canaries/CanaryTests.swift:28`. |
| M7 | Fixed | A10 checks a real AX-capable GUI helper before stopping it, confirms the stop, and requires the expected AX error, elapsed range, and recovery. The worker read has an outer deadline. The 08-11 report records a live `.cannotComplete` response after 505 ms. `AltTab/AltTabTests/Canaries/CanaryTests.swift:207`, `AltTab/AltTabTests/Canaries/CanaryTests.swift:238`, `AltTab/AltTabTests/CanaryExpectations/macos-26.json:54`. |
| M8 | Fixed | The shared-path exposure is addressed for both title-bearing files. The writers now use the user's Logs directory, with directory mode `0700` and file mode `0600`. The event log rotates, and the dump is replaced. Raw titles remain by design in these private Debug files. Files created by earlier builds require separate cleanup. `AltTab/AltTab/DebugEventLog.swift:46`, `AltTab/AltTab/DebugEventLog.swift:55`, `AltTab/AltTab/WindowDiagnostics.swift:10`, `AltTab/AltTabTests/Services/WindowDiagnosticsTests.swift:67`. |
| m1 | Fixed | Release supplies nil sinks. Diagnostic expressions, including `inputContext` and the element PID query, are lazy. Unhide, make-key, both public-path raises, covered re-raise, and the new acquire-and-raise run outside the lazy messages. Stale-element healing and origin repair still execute independently of logging. The eight-path switch test compares writes and outcomes with both sinks, and a tracker test checks delivery with no sink. `AltTab/AltTab/Observability.swift:18`, `AltTab/AltTab/WindowSwitcher.swift:253`, `AltTab/AltTab/WindowSwitcher.swift:288`, `AltTab/AltTab/WindowSwitcher.swift:324`, `AltTab/AltTab/WindowSwitcher.swift:369`, `AltTab/AltTab/WindowSwitchTypes.swift:186`, `AltTab/AltTab/WindowSwitchTypes.swift:243`, `AltTab/AltTabTests/Services/WindowSwitcherTests.swift:296`, `AltTab/AltTabTests/Integration/WindowTrackerTests.swift:66`. |
| m2 | Fixed | Every token records its last mention. Trimming a checkpoint prefix releases entries last mentioned before the first retained line, while keeping tokens present in surviving checkpoints. The churn test checks the bound, retained identities, and non-reuse. `AltTab/AltTab/TraceEncoder.swift:31`, `AltTab/AltTab/TraceEncoder.swift:46`, `AltTab/AltTab/TraceRecorder.swift:177`, `AltTab/AltTabTests/Replay/TraceRecorderTests.swift:198`. |
| m3 | Fixed | The unconditional test and its Xcode project references were removed. The host-behavior checks remain. `AltTab/AltTabTests/SanityAppEnvironmentTests.swift:15`. |

### New major findings

1. **08-08 drops the newly acquired element at the store boundary.** After a successful elementless raise, the switch reports the original CGWindowID plus the acquired element. The reducer sends both IDs to `rekey`, whose first guard returns when they are equal. A same-ID candidate stays a candidate unless a separate AX event repairs it, so a later switch can repeat the slow elementless path. The unit test stops at the report and the fixture only asserts that the window remains listed. Update the surviving node's membership on a same-ID landing, and test a candidate through switch completion and store readback with no AX notifications. `AltTab/AltTab/WindowSwitcher.swift:293`, `AltTab/AltTab/WindowSwitcher.swift:301`, `AltTab/AltTab/WindowTree.swift:84`, `AltTab/AltTab/WindowTree.swift:215`, `AltTab/AltTabTests/Services/WindowSwitcherTests.swift:246`, `AltTab/AltTabTests/Fixtures/08-08-focused-never-raised/expect.json:2`.
2. **08-08 can raise a background app's previously focused window.** The new trigger checks the target app's focused-window ID without checking the system front PID. If SkyLight fails to make the app frontmost, or the user moves focus elsewhere during acquisition, the target can still be its app's last focused window. The ticket guard only detects another AltTab request. The new path can issue AXRaise based on background or stale focus. Require the exact target in the front app before this corrective raise and recheck after potentially blocking acquisition. Cover a matching focused-window ID with a different front PID and a front-app change during acquisition. `AltTab/AltTab/WindowSwitchTypes.swift:108`, `AltTab/AltTab/WindowSwitcher.swift:290`, `AltTab/AltTab/WindowSwitchTypes.swift:186`, `AltTab/AltTab/SystemWindowControl.swift:97`.

### New minor findings

1. **Replay reactions can be unlocked by an earlier switch.** The matcher accumulates function names and element tokens for the entire replay. After any previous call satisfies a reaction, ordinary answers for its key become ineligible, even on a later request. Two attempts at the same window and element can therefore reuse the first attempt's synthetic landing and hide that the second attempt skipped its raise. Scope reactions to the triggering switch attempt and matching call arguments, and test two attempts with different outcomes. `AltTab/AltTabTests/Replay/ReplayAnswers.swift:58`, `AltTab/AltTabTests/Replay/ReplayAnswers.swift:78`, `scripts/fixture.py:177`.
2. **Resumed traces omit the evidence needed to reproduce an overtaken scan.** The newest remembered CG sample is absent from checkpoints. The facts decorator discards original sample stamps, and replay reassigns stamps while starting without any worker calls queued before the checkpoint. A checkpoint taken after liveness removes a candidate but before an older scan completes cannot reproduce how the pending scan was rejected. Capture the sample and relative acquisition order needed by replay, or resume from a checkpoint before those concurrent inputs. The held-scan tracker tests cover the live reducer path independently. `AltTab/AltTab/WindowTree.swift:22`, `AltTab/AltTab/TraceCheckpoint.swift:42`, `AltTab/AltTab/TraceTaps.swift:47`, `AltTab/AltTabTests/Replay/ReplaySession.swift:107`, `AltTab/AltTabTests/Replay/ReplayWindowFacts.swift:58`.
3. **Adding a newer canary baseline will break the ordinary fallback test.** The test hard-codes 26 as the newest shipped baseline. Adding the next macOS file as instructed makes every still-unknown fallback case return the new major and fail. Exercise fallback with an isolated baseline directory, or derive the expected newest file from the shipped fixtures. `AltTab/AltTabTests/Canaries/CanaryContractTests.swift:23`, `AltTab/AltTabTests/Canaries/Canary.swift:24`.

**Verification.** `git diff --check` passed. Strict SwiftLint passed for the 43 files selected by the repository configuration. All 12 fixture scrubs and all 13 Python fixture-tool tests passed. The Docker runs used archives of `bdc1f0f` with networking disabled. AppKit tests, the live canaries, and Release binary inspection were not rerun under Docker. The named 08-08 lane report was absent, so the committed 08-08 summary supplied its validation context.

## Re-review 2

Reviewed `bdc1f0f..58403cb`. **3 fixed, 4 partial, 0 not fixed. New findings: 0 blockers, 1 major.**

| Prior item | Verdict | Evidence at `58403cb` |
|---|---|---|
| M3 · Stale CG fallback | Partial | The new test covers a scan whose CG and Space samples both predate a newer partial snapshot. In production the two reads can straddle the liveness lane. Suppose CG samples on Space A, liveness then publishes a partial Space B snapshot, and the scan takes its own Space B snapshot afterwards. If both B snapshots omit the window, the CG bit from A still wins: the comparison uses the later of the two scan stamps and accepts the scan's Space snapshot before making that comparison. Compare the CG row's own stamp with the independent placement evidence and test the interleaving between the two reads. `AltTab/AltTab/WindowFacts.swift:174`, `AltTab/AltTab/WindowTree.swift:279`, `AltTab/AltTab/WindowTree.swift:358`, `AltTab/AltTabTests/Integration/WindowTrackerTests.swift:393`. |
| M5 · Replay snapshots at confirmation | Fixed | Replay now opens the real view model on the recorded open, reads the store before invoking liveness, and retains that list until the request. Older traces without an open use the explicit request-time fallback. The test covers both an element learned and a window removed during the hold. `AltTab/AltTabTests/Replay/ReplaySession.swift:174`, `AltTab/AltTabTests/Replay/ReplaySession.swift:181`, `AltTab/AltTabTests/Replay/ReplaySession.swift:254`, `AltTab/AltTabTests/Replay/ReplayHarnessTests.swift:196`. |
| Major 1 · Same-ID landing loses its AX element | Fixed | The reducer now saves the AX element even when the ID stays the same. The test exercises the switch, the completion, and the next store read with no intervening AX notification. The overwrite of an already confirmed element is a separate regression below. `AltTab/AltTab/WindowTree.swift:84`, `AltTab/AltTab/WindowTree.swift:204`, `AltTab/AltTabTests/Services/WindowSwitcherTests.swift:314`. |
| Major 2 · Corrective raise with background focus | Partial | The new guards reject a background app at the trigger and re-observe after acquisition. Both new tests exercise those guards. The second observation reads the front PID first, then performs blocking AX reads and WindowServer queries. If the user leaves during that observation, the app can keep reporting its last focused window. The cached front PID and that AX answer can still authorize a raise. Read the focused-window ID first and sample the front PID immediately before the corrective write. Test a foreground change during the second observation. `AltTab/AltTab/WindowSwitcher.swift:290`, `AltTab/AltTab/WindowSwitchTypes.swift:192`, `AltTab/AltTab/SystemWindowControl.swift:97`, `AltTab/AltTabTests/Services/WindowSwitcherTests.swift:289`. |
| Minor 1 · Replay reaction leaks across attempts | Partial | A new attempt clears the trigger set, and the generated triggers now name the window or element. This covers the reported case where the second attempt never raises. The synthetic answers themselves still span the whole trace. If a later attempt to the same window raises the same element, the old reaction becomes eligible again. The latest-answer fallback can return that synthetic landing even after it was consumed for the first attempt, while suppressing the ordinary result recorded for the second. Associate each synthetic answer with its originating attempt or time interval. `AltTab/AltTabTests/Replay/ReplayWindowControl.swift:55`, `AltTab/AltTabTests/Replay/ReplayAnswers.swift:78`, `AltTab/AltTabTests/Replay/ReplayAnswers.swift:88`, `AltTab/AltTabTests/Replay/ReplayHarnessTests.swift:151`. |
| Minor 2 · Checkpoints miss unfinished inputs | Partial | Tracker work is counted and import prefers idle checkpoints. The recorder still retains and saves a busy starting checkpoint if a later idle point has yet to become eligible for trimming. Replay always takes the first checkpoint and gives no indication that its pending inputs are unavailable. An idle checkpoint can also fall after the user opened the switcher and liveness finished, but before confirmation. It has no record of the open list, so replay can silently fall back to the newer list. Select an idle checkpoint before the event being investigated, account for open sessions, and report when no complete start exists. `AltTab/AltTab/TraceSession.swift:51`, `AltTab/AltTab/TraceRecorder.swift:178`, `AltTab/AltTab/TraceRecorder.swift:225`, `AltTab/AltTabTests/Replay/ReplaySession.swift:104`, `AltTab/AltTabTests/Replay/ReplaySession.swift:181`, `scripts/fixture.py:122`. |
| Minor 3 · Future canary file breaks fallback test | Fixed | The fallback test creates its own two baseline files, and the shipped-files test discovers actual versions. Adding a newer baseline no longer changes the fallback test's inputs. `AltTab/AltTabTests/Canaries/Canary.swift:17`, `AltTab/AltTabTests/Canaries/CanaryContractTests.swift:13`, `AltTab/AltTabTests/Canaries/CanaryContractTests.swift:29`. |

### New major

**A same-ID switch report can overwrite a newer AX element from the tracker.** The same-ID branch now changes membership on every successful landing. For example, a switch captures element A, then a focus event supplies its replacement B for the same CGWindowID before the switch report is applied. Verification checks the focused window ID, so it can succeed on B while the report still carries A. The new unconditional assignment replaces B with stale A, which the next switch will use. This assignment was previously a no-op for a stable ID. Promote an unconfirmed candidate and update an existing confirmed element only if it still matches the request's element or the report has newer verified element evidence. Add a reducer or held-completion test that applies the newer focus fact before the old report. `AltTab/AltTab/WindowTree.swift:84`, `AltTab/AltTab/WindowTree.swift:204`, `AltTab/AltTab/WindowSwitcher.swift:76`, `AltTab/AltTab/WindowSwitcher.swift:362`, `AltTab/AltTab/WindowSwitchTypes.swift:214`.

**Verification.** `git diff --check` passed. Offline Docker runs from the pinned commit passed strict SwiftLint for 43 files, scrubbing all 12 fixtures, and 14 fixture-tool tests. The AppKit tests, canaries, and Release binary checks were not rerun. The native test results quoted by 08-12 are from the lane report.

## Re-review 3

`58403cb..0f257af` · **3 fixed, 1 documented limit acceptable, 1 not fixed, 0 new blockers.**

- **New major · Fixed.** The landing retains the tracker's newer AX element and can still replace the stale element it started from. `AltTab/AltTab/WindowTree.swift:85`, `AltTab/AltTabTests/Services/WindowSwitcherTests.swift:329`.
- **M3 · Fixed.** CG fallback compares the row stamp with the already accepted Space snapshot before accepting the scan's own snapshot. The straddled-scan test covers the original interleaving. `AltTab/AltTab/WindowTree.swift:288`, `AltTab/AltTabTests/Integration/WindowTrackerTests.swift:414`.
- **Major 2 · Fixed.** The second observation samples the front PID after AX and WindowServer reads, closing the blocking-read window. The final read and write are still separate calls. `AltTab/AltTab/SystemWindowControl.swift:111`, `AltTab/AltTabTests/Services/WindowSwitcherTests.swift:354`.
- **Minor 1 · Not fixed.** Reaction ownership still depends on virtual time. If a notification falls between the second request and its recorded `isRunning` answer, the matcher can reuse the first attempt's answer without advancing time. A second raise of the same element can then unlock the first synthetic landing. `AltTab/AltTabTests/Replay/ReplaySession.swift:192`, `AltTab/AltTabTests/Replay/ReplayAnswers.swift:94`, `AltTab/AltTabTests/Replay/ReplayAnswers.swift:106`.
- **Minor 2 · Documented limit acceptable.** The importer warns about missing inputs and the harness documents the checkpoint limits, including direct saved-trace replay. Tracker tests cover scan interleaving. `scripts/fixture.py:205`, `AltTab/AltTabTests/Replay/README.md:8`.

Offline Docker passed 12 fixture scrubs and 15 fixture-tool tests. Native AppKit checks were not rerun.
