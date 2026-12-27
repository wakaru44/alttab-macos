---
phase: 07-window-tree
plan: 05
subsystem: window model (reconcile), tracker, diagnostics
tags: [uat-fix, spaces, reconcile, noise-filter, debug-dump]
dependency_graph:
  requires: [07-04]
  provides: [confirmed-window survival across Space switches, settle rescan, untitled-candidate filter, WindowDiagnostics]
key_files:
  created:
    - AltTab/AltTab/WindowDiagnostics.swift (#if DEBUG)
    - AltTab/AltTabTests/Services/WindowDiagnosticsTests.swift
  modified:
    - AltTab/AltTab/WindowTree.swift (rule 2; candidateRejection with reasons; namesAvailable)
    - AltTab/AltTab/WindowTracker.swift (settle executor; spaceOrWakeChanged)
    - AltTab/AltTab/AppDelegate.swift (shared SystemWindowFacts; switcherOpened → liveness + Debug dump)
    - AltTab/AltTabTests/Services/WindowTreeReconcileTests.swift, Integration/WindowTrackerTests.swift
metrics:
  tests: 224 -> 235 (all green)
  coverage: 72.12% (1694/2349), minimum 60%
  analyze, lint (0), Release build (0 warnings): green; Release binary has no dump code
---

# 07-05 Summary: other-Space windows vanished after a Space switch

## Root cause

Rule 2 of `WindowTree.reconcile` dropped any known window that AX did not list and that CG reported on screen
("on screen and not in AX = not a window"). That holds for never-confirmed CG surfaces. It is wrong for real
windows during a Space switch. The `activeSpaceDidChange` scan sees AX already answering for the new Space, while
CG can still report the windows of the Space just left as on screen. Every Space switch then deleted the
previous Space's windows. Nothing re-admitted them until the next scan, and the next scan comes only at the next
Space change, wake, launch or destroyed element. In daily use this leaves exactly what the founder saw: the
current Space's windows plus the minimized and hidden ones (both listed by AX) and nothing from other Spaces.

Evidence:
- Live probe on this machine: the real `WindowTree` + `SystemWindowFacts` compiled into a scratch binary. After
  start + one full scan, 21 other-Space windows are listed. So start + grant, the candidate admission,
  `orderedWindows` and the switcher are not the problem: nothing downstream filters `.candidate` or `.elsewhere`,
  and empty titles were not filtered.
- Mutation: with the old rule back, `testSpaceSwitch_windowsOfTheSpaceJustLeft_stayListed` fails
  (`[3]` instead of `[1, 2, 3]`). With the fix it passes.
- **Not observed:** the stale on-screen flag during the transition is inferred from the symptom and the code. It
  was not seen live, because the lane cannot drive Spaces. The new Debug dump confirms or refutes it in the
  founder's session.

The start + grant sequence named in the brief is covered as a regression test
(`testStartThenGrant_listsOtherSpaceWindowOfRegularApp`). It already passed before the fix.

## Fix

1. A confirmed window (AX vouched for it once) dies only when CG no longer has it, or its app quits, or its
   element is destroyed. Only never-confirmed candidates are dropped for being on screen without AX.
2. One follow-up full scan after each Space change or wake, once the transition has settled (main, 1 s). This
   admits candidates that were still reported on screen during the first scan. It is one shot per event, not a
   timer.
3. Noise filter without name lists. When CG returns window names (Screen Recording granted), a CG-only candidate
   needs a title. On this machine that removed 10 untitled off-screen surfaces, most of them 500×500 at (0, 829)
   (one per app: Godot, Steam, Code, iTerm2, Slack, Grok Bot, TeamViewer, Herdr), with no real window lost:
   24 → 14 listed. AX-confirmed windows are never filtered by title. AutoFill, Open and Save Panel Service and
   loginwindow are not regular apps, so `activationPolicy == .regular` already excludes them (verified on this
   machine: 17 regular apps, none of those).
4. `WindowDiagnostics` (#if DEBUG): on every switcher open, `/tmp/alttab-store.json` is written on a utility
   queue. It holds apps, windows (id, pid, app, title, membership, placement, bounds), recency, and every
   layer-0 CG row of a running regular app with `inStore` and, if missing, `candidateRejection`.

## For the founder's next run

Open the switcher on Desktop 1 after visiting Desktop 2, then read `/tmp/alttab-store.json`. Any real window with
`"inStore": false` shows its rejection reason.
