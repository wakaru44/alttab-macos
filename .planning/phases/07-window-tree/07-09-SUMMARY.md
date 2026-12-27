---
phase: 07-window-tree
plan: 09
subsystem: switch
tags: [verified-switch, restore-first, stale-identity, app-fallback, spaces, superseding]
dependency_graph:
  requires: [07-08]
  provides: [observed outcomes, corrected order, reacquisition, reopen fallback, SpacesProbe]
key_files:
  created:
    - AltTab/AltTab/SystemWindowControl.swift (system adapter, split out of WindowSwitcher.swift)
  modified:
    - AltTab/AltTab/WindowSwitcher.swift (rewritten: preflight, restore, focus, verify, generation)
    - AltTab/AltTab/PrivateWindowAPI.swift (SpacesProbe; left-button state in the SkyLight log detail)
    - AltTab/AltTab/SwitcherViewModel.swift (async switch; recency only on switched)
    - AltTab/AltTab/WindowTracker.swift (rescan(pid:) for the app fallback)
    - AltTab/AltTab/AppDelegate.swift (fallback rescan wiring)
    - tests: WindowSwitcherTests (rewritten), WindowSwitchDoubles, SwitcherControllerTests
metrics:
  tests: 272 -> 283 (all green)
  coverage: 75.77% (2252/2972), minimum 60%
  analyze, lint (0), Release build (0 warnings): green
---

# 07-09 Summary: honest, correctly ordered switching

## What was wrong (07-CODEX-SWITCH-REVIEW, confirmed in code)

- **False success.** `.switched` was returned as soon as SkyLight ran, before anything was observed. In the
  founder's VS Code case, focus moved but the display did not, and the outcome still said switched.
- **Restore skipped.** The live minimized state was read only when the cached placement already said "minimized"
  or "hidden". A window the store classed as current or elsewhere (Steam) was never restored, and a window
  without an element was never restored at all.
- **Stale identity.** A stale cached element was used as is. Lookup searched only the current-Space AX list.
- **A step upstream does not do:** a `kAXMain` write before every raise.

## Corrected sequence (07-CONTEXT §9.1)

1. Preflight: live PID; validate the element, else reacquire it (AXWindows, then focused/main, then remote token);
   live hidden and minimized state; current ID.
2. Restore first: unhide, then unminimize, each awaited for up to 1 s; refresh the ID.
3. SkyLight front plus make-key, then AXRaise. A failed raise reacquires the element and raises again.
4. Verify by sampling every 100 ms for up to 1.5 s. Success needs: the exact window focused by its app, that app
   front, the window on screen, and its Space visible.
   - Covered: re-raise once.
   - Never shown: one more SkyLight round.
   - Shown but not focused: `appOnly`.
5. AX-less window: one short exact attempt, then reopen the app (Dock-click semantics, which restores a minimized
   window), a deep rescan, and `appOnly` unless the exact window is verified.
6. A newer switch supersedes a pending one. Recency records only `switched`.

The whole switch runs on a serial background queue, so main and the hotkey tap are never blocked by AX or polling.

## Dropped, and why

- **`SpaceTransitionClock` and the fixed 0.4 s settle before focusing.** The foreman's transition theory is unproven:
  the preceding Space change was about 3 s before the failed switch (Codex review). Verification plus one more
  round covers the observed failure without guessing a cause.
- **The NSRunningApplication.activate last resort after two rounds.** It can front the app's default window instead
  of the chosen one; upstream never does it for a known window. Activation remains only on the public path (no
  SkyLight) and inside the AX-less reopen fallback.
- **The kAXMain pre-write in raise.** Upstream writes it only for sibling selection during a mouse drag.
- **The +300 ms frontmost probe.** Verification samples replace it.

## Gaps stated

- **Make-key byte layout.** The local upstream copy does not contain `WindowFocusEvent` (the record builder that
  `makeKeyWindow` calls; it reads the left-button state and needs off-content coordinates in both fields, plus a
  paired down/up). AltTab keeps the Hammerspoon layout: kinds 0x01/0x02 as the pair, coordinate bytes 0x20–0x2F
  = 0xFF. The left-button state is logged next to the SkyLight codes. If H26 still fails, port `WindowFocusEvent`
  from upstream.
- **Space visibility.** It uses `CGSCopySpacesForWindows`. When a window's Spaces are unknown, CG on-screen decides.
- **Steam.** Reopen is a plausible fallback, not proof (upstream issue #5284). H27 checks it.
- No candidate removal was added (ADR 0003).
