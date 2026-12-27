---
phase: 07-window-tree
plan: 06
subsystem: window model (reconcile)
tags: [founder-rule, evidence-only-removal, property-test]
dependency_graph:
  requires: [07-05]
  provides: [evidence-only removal invariant]
key_files:
  modified:
    - AltTab/AltTab/WindowTree.swift (two non-evidence removals deleted; one global CG-evidence removal)
    - AltTab/AltTabTests/Services/WindowTreeReconcileTests.swift (property test, candidate Space transition, app-list absence)
    - .planning/phases/07-window-tree/07-CONTEXT.md (§6 rule 2, I7)
metrics:
  tests: 235 -> 239 (all green)
  coverage: 72.18% (1699/2354), minimum 60%
  analyze, lint (0), Release build (0 warnings): green
---

# 07-06 Summary: a window leaves the store only on evidence that it is gone

Founder rule (Q6, restated): a window leaves the store only when it is positively gone: app terminated, AX
element destroyed, or a successful, non-empty CG answer no longer has its ID. Never because AX did not list it,
and never because CG says it is on screen.

## Removal audit (every removal path of the store)

| Path | Evidence | Verdict |
|---|---|---|
| `.appTerminated` → removeApp | NSWorkspace terminate notification | kept |
| `.elementDestroyed` → removeWindow(matching:) | AX destroyed notification for that element | kept |
| `.alive(ids)` | successful non-empty CG answer (empty set ignored; failed call sends nothing) | kept |
| `.scanned`: window ID absent from CG and not AX-listed in that scan | successful non-empty CG answer (empty-CG scans ignored) | kept. Now applied to windows of every app, not only the scanned ones |
| `.scanned`: candidate on screen while AX answered without it (`WindowTree.swift:321` in 07-05) | none | **deleted** |
| `.scanned` full: app absent from the running-apps list → app and all its windows removed | none for the windows | **deleted**: the node goes only once it has no windows; the windows go only when CG drops them |

`WindowTracker`, `WindowStore` and `WindowCapture` remove nothing on their own. The tracker only sends the
events above, and the thumbnail cache only forgets windows the store reported as removed.

The candidate filter (layer, size, alpha, "on screen but not in AX", untitled while names are available)
still decides admission only.

## Tests

- `testRandomScans_withoutEvidence_neverRemoveAWindow`: 200 seeded rounds of 30 steps. In each step AX omits any
  subset of windows or fails, CG keeps every ID with a random on-screen flag, scans are full or partial, and
  `.alive` carries every ID. No window is ever removed, and the invariants hold after every step.
- `testCandidate_spaceTransition_isKept`, `testKnownCandidate_onScreenButNotInAX_isKept` (was `…isRemoved`),
  `testFullScan_appAbsentFromRunningList_keepsWindowsCGStillHas`, `testWindowsOfUnscannedApps_dieWhenCGDropsThem`.
- Mutation check: re-adding the 07-05 candidate removal makes the property test, the candidate Space-transition
  test and the on-screen candidate test fail.

## Trade-off, stated

An off-screen helper surface that passes the admission filter stays listed until the window server drops it.
The 07-05 title rule keeps most of these out at admission when Screen Recording is granted. Without Screen
Recording, more may be listed (UAT H6 and H16 show them).
