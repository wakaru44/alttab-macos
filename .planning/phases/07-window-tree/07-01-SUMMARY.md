---
phase: 07-window-tree
plan: 01
subsystem: window model
tags: [window-tree, reducer, reconciliation, spaces, hidden, fullscreen, spike]
dependency_graph:
  requires: [06-05]
  provides: [WindowTree, WindowEvent, Membership, WindowState, Placement, WindowFactsProviding, SystemWindowFacts]
key_files:
  created:
    - AltTab/AltTab/WindowTree.swift
    - AltTab/AltTab/WindowFacts.swift
    - AltTab/AltTabTests/Services/WindowTreeTests.swift
    - AltTab/AltTabTests/Services/WindowTreeReconcileTests.swift
    - AltTab/AltTabTests/Services/WindowFactsTests.swift
    - AltTab/AltTabTests/Helpers/TreeFacts.swift
  modified:
    - AltTab/AltTab/WindowModel.swift (WindowInfo: placement, axElement; isMinimized computed)
    - AltTab/AltTab/Protocols.swift, AccessibilityService.swift (axWindowsIfAvailable: nil = AX failed, [] = none)
    - AltTab/AltTab/WindowEnumerationService.swift (placement instead of isMinimized; deleted in 07-03)
    - AltTab/AltTab.xcodeproj/project.pbxproj (6 new files)
    - AltTab/AltTabTests/Helpers/WindowInfoFactory.swift, Mocks/MockAccessibilityService.swift (failingPIDs)
decisions:
  - "AX is the membership source (lists real windows, current Space + minimized); CG .optionAll is the liveness source (all Spaces, hidden, minimized, fullscreen)"
  - "Known windows AX no longer lists survive while CG has them off screen (other Space); on screen and not in AX = not a window"
  - "CG-only never-seen windows enter as .candidate: layer 0, >= 100x100, alpha > 0, not on screen while AX answered"
  - "AX failure (nil) is not 'no windows': CG liveness decides for that app"
  - "Foreman A1-A4 applied: single window->app edge; Membership/WindowState/Placement enums; WindowEvent + pure reducer; no AX polling, .alive(ids) liveness event for switcher open"
  - "A2 refinement: stored WindowState has 3 cases; appHidden is derived in Placement from the app node (O(1) hide, unhide keeps minimized)"
  - "No new SPI. _AXUIElementCreateWithRemoteToken, CGSCopySpacesForWindows, _SLPSSetFrontProcessWithOptions recorded as fallbacks with risk (07-CONTEXT §4)"
metrics:
  tests: 200 -> 251 (all green); new: WindowTreeTests 23, WindowTreeReconcileTests 22, WindowFactsTests 6
  lint: 0 violations (strict)
---

# 07-01 Summary: window tree model, reducer and facts

## Spike verdict (riskiest unknown)

The lane cannot run the app, so this is a reading of the code, Apple's headers and how other switchers behave.
It is not an observation. Each point has a row in 07-HUMAN-UAT (written in 07-04).

- **Listing windows on other Spaces and of hidden apps with public API: yes, with one gap.**
  `CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements])` returns every window-server window, so it can
  tell whether an ID is alive anywhere. It cannot tell which entries are real windows. AX `kAXWindowsAttribute`
  can, but only for the current Space and minimized windows.
  AltTab bridges the gap with memory: a window confirmed by AX once stays listed while CG keeps it alive.
  Windows that already sat on another Space before AltTab started are admitted by a size/layer/alpha heuristic as
  `.candidate`. Junk that passes the heuristic is the residual risk (UAT H6). The fix, if needed, is the
  `_AXUIElementCreateWithRemoteToken` brute force (SPI).
- **Activating a window on another Space: plausible with public API plus the existing `_AXUIElementGetWindow` SPI.**
  An AX element cached while the window was visible stays usable after the window leaves the Space. `kAXMain` and
  `AXRaise` on it, then `NSRunningApplication.activate()`, should make macOS switch to that window's Space
  (default "switch to a Space with open windows" setting). Candidates have no element, so only their app is
  activated (UAT H5). The fallback, if needed, is `_SLPSSetFrontProcessWithOptions` (SPI).

## What was built

- `WindowTree`: apps, windows (each pointing at its app: the only edge), one recency list. It is changed only by
  `apply(WindowEvent)`, and `violations()` checks the invariants.
- Reconciliation (`.scanned`): the 07-CONTEXT §6 rules, z-order seeding for new windows, and stable order for
  surviving windows.
- `.alive(ids)`: the CG liveness pass that runs when the switcher opens (A4).
- `SystemWindowFacts`: CG row parsing (pure, tested), AX scan through `AccessibilityProviding`, and
  regular-app facts that exclude AltTab.
- No production caller uses the tree yet: that is 07-02/07-03, held for the founder's architecture steering.

## Offered commit message

```
feat(window-tree): own the window model as a pure reducer (07-01)

WindowTree holds apps, windows (each pointing at its app) and one
recency order across apps, changed only by WindowEvent. Reconciliation
trusts AX for membership and CGWindowList(.optionAll) for liveness, so
windows on other Spaces, of hidden apps and fullscreen windows stay
listed. Membership, WindowState and Placement are enums, not flags.

Tests 200 -> 251; lint clean. No caller migrated yet.

Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>
```
