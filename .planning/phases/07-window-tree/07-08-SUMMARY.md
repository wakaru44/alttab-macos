---
phase: 07-window-tree
plan: 08
subsystem: switch (SkyLight), diagnostics
tags: [fullscreen, skylight, stale-window-id, switch-log, founder-uat]
dependency_graph:
  requires: [07-07]
  provides: [alt-tab-macos focus semantics, stale-ID re-resolution at switch time, switch log]
key_files:
  modified:
    - AltTab/AltTab/PrivateWindowAPI.swift (focus returns result codes; never gates on them)
    - AltTab/AltTab/WindowSwitcher.swift (FocusAttempt, windowID(of:), frontmostDescription, step log, public path extracted)
    - tests: WindowSwitcherTests, WindowTreeTests, WindowSwitchDoubles
metrics:
  tests: 266 -> 272 (all green)
  coverage: 74.50% (2001/2686), minimum 60%
  analyze, lint (0), Release build (0 warnings): green
---

# 07-08 Summary: switching into fullscreen windows

## Root cause (from code; the founder's log had no switch entries)

The SkyLight adapter returned false whenever `_SLPSSetFrontProcessWithOptions` returned a non-zero code. The
switch module then fell back to the public path: AX raise followed by `NSRunningApplication.activate()`.
Activating an app that has both a fullscreen window and normal windows fronts a normal window, or stays on the
current Space. That matches the founder's report: other-Space windows switch correctly (the public path covers
them), fullscreen windows do not.

alt-tab-macos (from memory of its source, not re-read in this lane: `Window.focus()` in `Window.swift`, with
`makeKeyWindow` ported from Hammerspoon issue 370) does it this way:
1. `GetProcessForPID(pid, &psn)`
2. `_SLPSSetFrontProcessWithOptions(&psn, cgWindowId, SLPSMode.userGenerated)` (0x200)
3. `makeKeyWindow(psn)`: two 0xF8-byte records sent through `SLPSPostEventRecordTo`. Byte 0x04 = 0xF8;
   byte 0x08 = 0x01 or 0x02; byte 0x3A = 0x10; bytes 0x20..0x2F = 0xFF; the window ID at 0x3C.
4. `axUiElement.focusWindow()` (AXRaise).

It ignores the return codes and never calls `activate`. AltTab now does exactly this: the codes are recorded in
the log and never gate the switch. The public path runs only when the symbols are missing or the process has no
PSN.

**Not observed:** the lane cannot drive a fullscreen Space. The switch log will show the SkyLight codes and the
window that was really frontmost 300 ms later (UAT H23–H25).

## Stale window IDs

A fullscreen transition re-creates the window-server window under a new ID; the founder's log shows Chrome
8421 removed and 8518 added. The AX element stays the same.

- **In the store:** the new ID is confirmed through the element, and the old ID leaves only when CG drops it
  (`testFullscreenTransition_newIDConfirmedWithSameElement_oldIDLeavesOnCGEvidence`). The deep scans of 07-07 at
  Space change and settle give the fullscreen window an element even when plain AX does not list it during the
  transition.
- **At switch time:** if the chosen entry still carries an older ID, the switch re-reads the element's current
  ID and focuses that one (`id 3->8518` in the log).

## Switch log (Debug builds, `/tmp/alttab-events.log`)

```
switch 3 Chrome placement=elsewhere confirmed: element=cached, id 3->8518, skylight setFront=0 makeKey=[0, 0], raise=true -> switched
switch 3 +300ms frontmost: Google Chrome pid 3485 window 8518
```

Release builds neither write the log nor run the 300 ms AX probe.
