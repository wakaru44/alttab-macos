---
phase: 07-window-tree
plan: 07
subsystem: discovery (SPI), switch (SPI), panel, hotkeys, diagnostics
tags: [remote-token, skylight, grid-panel, event-log, founder-uat]
dependency_graph:
  requires: [07-06]
  provides: [RemoteTokenWindowDiscovery, SkyLightWindowFocus, deep scans, SwitcherGridLayout, grid panel, row moves, DebugEventLog]
key_files:
  created:
    - AltTab/AltTab/PrivateWindowAPI.swift (all new SPI; dlsym; nil = public fallback)
    - AltTab/AltTab/SwitcherGridLayout.swift (pure layout math)
    - AltTab/AltTab/DebugEventLog.swift (/tmp/alttab-events.log, Debug only)
    - AltTab/AltTabTests/Views/SwitcherGridLayoutTests.swift
  modified:
    - AltTab/AltTab/WindowFacts.swift (discoverWindows seam; scan(pids:deep:confirmed:))
    - AltTab/AltTab/WindowTracker.swift (deep scans, reasons, event-log lines, rejection reasons)
    - AltTab/AltTab/WindowSwitcher.swift (focusWindow first; SystemWindowControl uses SkyLight)
    - AltTab/AltTab/SwitcherPanel.swift (grid, active screen, vertical scroller only past minimum size)
    - AltTab/AltTab/HotkeyStateMachine.swift, HotkeyManager.swift, SwitcherController.swift, SwitcherViewModel.swift (up/down)
    - docs/adr/0002-public-api-first-for-spaces.md (update: SPI in use, where, fallback)
    - tests: WindowSwitcherTests, WindowFactsTests, WindowTrackerTests, SwitcherPanelTests, SwitcherControllerTests,
      HotkeyStateMachineTests, mocks
metrics:
  tests: 239 -> 266 (all green)
  coverage: 74.27% (1954/2631), minimum 60%
  analyze, lint (0), Release build (0 warnings): green; Release binary has no debug log or dump paths
---

# 07-07 Summary: full list from launch, exact switch into fullscreen, every window visible

## Diagnosis (task 1)

- **Static check of the Space-change path:** `activeSpaceDidChangeNotification` and `didWakeNotification` are
  observed on NSWorkspace's center. Each runs a full scan, plus one settle scan after 1 s (07-05). Both reach
  `.scanned`. Nothing on that path was dropping windows after 07-06.
- **The "thin list" was mostly the panel:** the founder's own `/tmp/alttab-store.json` (18:57Z) held 20 windows,
  and the foreman's live check found every titled CG window in the store. The panel was one row capped at 85 %
  of the screen width, so about 8 cells on a 1920-point screen. It scrolled only to follow the selection and had
  no scroller. Windows never focused since launch sat at the back of recency, out of view, until activating
  them moved them to the front. That matches "it filled only after activating certain windows".
- **What AX returns right after a Space change:** only the new Space's windows. Other-Space windows were
  candidates with no element. Without Screen Recording they also have no title, and activation could only bring
  their app forward. The remote-token discovery below closes that gap.
- From now on, the event log shows each step in the founder's session:
  - every Space change and wake;
  - every scan, with its reason, whether it was deep, CG row count and per-app AX counts (nil = AX failed);
  - every applied delta (store size, added and removed IDs);
  - the admission reason for every rejected window-like row;
  - every matched destroyed element.

## SPI (tasks 2 and 3), ADR 0002 trigger

- **Remote-token discovery:** builds AX elements for element IDs 0..<1000 per app (0.1 s budget per app) and
  keeps standard windows and dialogs.
  - It runs on the worker only, inside deep scans: start, grant, app launch, Space change and settle, wake.
  - It runs only for apps whose CG rows include window-like rows that are neither AX-listed nor already
    confirmed in the store. Destroyed-element rescans stay shallow.
  - Discovered windows enter the tree as confirmed: they get an element and a title without being visited.
  - Live check on the lane's machine, read only: a public scan confirmed 2 of 15 windows; a deep scan
    confirmed 11, 9 of them on other Spaces, in 0.32 s.
- **SkyLight exact-window focus:** `GetProcessForPID`, then `_SLPSSetFrontProcessWithOptions(psn, wid, 0x200)`,
  then two make-key event records.
  - It is the first step of every switch, after unhide and unminimize, and is followed by an AX raise.
  - It also works for candidates that have no element.
  - If it is missing or refused, the switch takes the 07-03 public path.
  - Outcomes are unchanged.
- Both symbols resolve on this macOS. **Not observed:** SkyLight focusing a fullscreen window (UAT H17). The
  lane does not run focus calls against the founder's desktop.

## Grid panel (foreman decision, old R10)

- **Layout:** `SwitcherGridLayout` is pure math: a row-major grid. Cells start at 180×160 and shrink in 5 % steps
  until the grid fits 85 % of the active screen's visible frame. The minimum scale is 0.65 (117×104). Only when
  even that does not fit does the grid scroll vertically, with a visible scroller.
- **Screen:** the panel opens on the screen with the mouse pointer (`SwitcherPanel.activeScreen`), not
  `NSScreen.main`.
- **Keys:** Tab, Shift-Tab and left/right keep recency order. Up/down move one row
  (`HotkeyAction.moveUp/moveDown`, then `SwitcherViewing.columnCount`, then `SwitcherViewModel.moveSelection`)
  and do not wrap past the top or bottom row.
- **Example:** 20 windows on a 1920×1050 visible area give 8 columns × 3 rows at full size, all visible.

## Not in this plan

- No Space labels in the UI.
- The event log has no rotation. It is Debug only and lives in /tmp.
