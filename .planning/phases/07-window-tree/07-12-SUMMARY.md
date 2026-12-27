---
phase: 07-window-tree
plan: 12
subsystem: window model, tracker, switch
tags: [codex-review-2, evidence-stamps, tombstones, space-placement, supersession, rekey]
dependency_graph:
  requires: [07-11]
  provides: [EvidenceClock, raw CG IDs, tombstones, SpaceSnapshot placement, registration tokens, SwitchReport, rekey]
key_files:
  created:
    - AltTab/AltTab/WindowTreeTypes.swift (domain types split out of WindowTree.swift, lint)
  modified:
    - WindowFacts.swift, WindowTree.swift, WindowTracker.swift, AppObservers.swift, PrivateWindowAPI.swift
      (SpacesProbe.snapshot, SkyLight front/makeKey split), SystemWindowControl.swift, WindowSwitcher.swift,
      WindowSwitchTypes.swift, SwitchRequests.swift, SwitcherViewModel.swift, WindowDiagnostics.swift
    - tests: WindowTreeEvidenceTests (new class), WindowTreeTests, WindowSwitcherTests, AppObserversTests,
      SwitcherPanelTests, doubles
  not touched: README.md (handed to the presentation lane; proposed facts in REPORT)
metrics:
  tests: 300 -> 325 (all green; 1 skipped explicitly: remote-token fixture needs AX trust for the test host)
  coverage: 77.56% (2720/3507), minimum 60%
  analyze, lint (0), Release build (0 warnings): green
---

# 07-12 Summary: Codex review 2 and N1

Every finding was checked against the code before it was fixed. All eight held.

| # | Finding | Verdict (evidence in code) | Fix | Tests |
|---|---|---|---|---|
| 1 | Blocker: stale negative evidence | **Confirmed.** CG was sampled before the AX sweep and liveness ran on another queue, yet absence removed any window. `parse` dropped rows that had a valid ID, and absence was judged on parsed rows | `EvidenceClock` stamps on every fact. A CG sample is stamped before the call. Each window keeps `lastSeen`. Absence removes a window only if `lastSeen` is older than the sample, and liveness uses the raw ID set | `testDelayedLiveness_olderThanANewWindow_doesNotRemoveIt`, `testDelayedScan_olderThanANewWindowOfAnotherApp_doesNotRemoveIt`, `testValidIDWithUnparseableMetadata_countsAsAlive` |
| 6 | Major: in-flight results resurrect | **Confirmed.** `.appLaunched` and `.focused` from a queued activation re-added a quit app. A pre-destroy scan re-added a closed ID. `forget` did not cancel a pending registration, and `finish` cleared `pending` regardless of whose it was | Tombstones for terminate and destroy, stamped with the event, so older app, AX and CG facts are ignored. Per-registration tokens in `AppObservers` | `testActivationResultAcquiredBeforeTermination_doesNotReaddTheApp`, `testScanAcquiredBeforeDestroy_doesNotReinsertTheClosedWindow`, `testFactsNewerThanTheTombstone_areApplied`, `testForgetWhileRegistering_cancelsTheRegistration`, `testStaleCompletion_doesNotClearANewerRegistration` |
| 4 | Major: superseded work writes or confirms | **Confirmed.** There was no check at entry or before unhide/unminimize/front. `.landed` could be returned after a supersede during `observe`. The async reopen could activate late | The ticket is checked at entry, after blocking reads, before each write and after every sample, before publishing success. `reopen(stillWanted:)` gates the deferred activation | `testSupersededBeforeStart_writesNothing`, `testSupersededDuringObserve_doesNotReturnSwitched`, `testElementless_supersededBeforeReopen_noReopen_andDeferredActivationGated`, `testPublicPath_superseded_noActivation` |
| 5 | Major: joins cut verification short | **Confirmed.** At the round cap a nudge ended polling with the old sample. The public and elementless paths consumed nudges too. A press between the terminal decision and `finish` got the old outcome | `Wait.acceptsRePress` is true only when a round can follow. `SwitchRequests.closeUnlessRePressed` makes the terminal decision atomic with joins | `testRePressAtTheRoundCap_doesNotCutVerificationShort`, `testRePressDuringPublicPath_doesNotEndItAsUnverified`, `testRePressAtTheTerminalDecision_buysOneMoreRound` |
| 7 | Major: covered reported as switched | **Confirmed.** After one re-raise the next covered sample returned landed | One re-raise, then an uncovered sample is required within the deadline; otherwise the outcome is `appOnly` | `testCoverPersistsAfterRefusedReRaise_notSwitched`, `testCovered_reRaisedOnce` |
| 3 | Major: placement from incomplete visibility | **Confirmed.** New and deminimized AX facts assumed the current Space. Placement came from CG's on-screen bit, and only for scanned apps | `SpaceSnapshot` (visible Space per display, plus window → Spaces from `CGSCopyWindowsWithOptionsAndTags` per Space, as upstream `Spaces.query` / `Windows.isShowing`). It is sampled off main in every scan and liveness pass and on display-topology changes, then applied to all known windows. Minimized takes precedence; CG is the fallback for unknown membership | `testHiddenSpaceWithStaleOnScreenBit_isElsewhere` (1459 hidden, stale true CG bit, 11 visible on the second display), `testSpacesEvent_updatesEveryKnownWindow_minimizedKeepsPrecedence_unknownKeepsFallback`, `testNewAXFact_takesPlacementFromTheSnapshot` |
| 2 | Major: first-attempt order | **Confirmed.** Front and make-key were one call before panel dismissal. `inputContext` IPC ran before AXRaise. Round 2 replayed the original origin repair | SkyLight seam split into `frontProcess` and `makeKey`. Each round runs front, `onFronted` (panel), make-key, raise, origin repair, with diagnostics after. A retry re-observes and captures a fresh origin. The last allowed round waits the full deadline | `testRound_frontThenPanelThenKeyThenRaise_noDiagnosticsBetween`, `testRetry_capturesAFreshOrigin_doesNotReplayTheOldRepair` |
| 8 | Minor: tests that cannot fail | **Confirmed** | The remote-token test opens a real window of the test host and asserts that discovery finds it; it is skipped explicitly when the SPI is missing or AX is not trusted. The panel test checks the scroll view's real `documentVisibleRect`, plus a 400-window grid with the last cell selected | `testRemoteTokenDiscovery_findsAKnownWindowOfThisProcess` (skipped in this run: the test host is not AX-trusted), `testShow_manyWindows_allCellsInsideThePanel_rowMajor`, `testOverflowingGrid_scrollsTheSelectedLastRowIntoView` |
| 9 | N1: landed window in store terms | The failing reducer test was written first and **shown red** on the HEAD reducer: `windowCreated(3)`, `focused(8518)` with the same element, `switchConfirmed(3)` gave `[3, 8518]` | Upsert rekeys a node whose element reappears under a new ID (same recency slot, twin merged). `SwitchReport` carries the landed ID and element, and the VM sends `.switchLanded(requested:landed:element:)`. A rekey is not a removal (ADR 0003) | `testSameElementUnderANewID_rekeysTheNode_noTwin` (red on HEAD, green now), `testSwitchLanded_rekeysAndFronts`, `testReport_landedIDAndElement_afterRecreation` |

Mutation checks: I put back the unstamped absence rule (in both liveness and scan) and removed the post-observe
supersede check. That made `testDelayedLiveness_…`, `testDelayedScan_…` and `testSupersededDuringObserve_…`
fail. The code was then restored.

## Notes

- The shape of item 9 differs from the brief's wording. `SwitchOutcome` stays a plain enum, because 60+ tests and
  callers compare it. `SwitchReport` (outcome + landed ID + element) is what the switch delivers to its caller.
- The reducer's `apply` carries one targeted lint disable (cyclomatic complexity). It is one case per event, each
  delegating to a named mutation.
- **Not proven live:** that the reordered first attempt lands the founder's case 1 (Chrome 6476 on Space 1459). It
  now matches upstream's order exactly. If it still misses, the per-round `input:` and `after:` lines show the
  display and Space state.
