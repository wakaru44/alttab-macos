# 0002. Public API first for Spaces

Status: accepted (2026-12-21)

## Context
Windows on other Spaces are not listed by AX. The usual fix is private SPI, which can break on any macOS update.

## Decision
Use public API only: AX for membership, `CGWindowListCopyWindowInfo` with `.optionAll` for liveness, and a cached `AXUIElement` per confirmed window. Private SPI (`_AXUIElementCreateWithRemoteToken`, `_SLPSSetFrontProcessWithOptions`) is added only if real use shows gaps.

## Consequence
- Known gap: a window on another Space that existed before AltTab launched may only activate its app until it has been visited once.
- No private-symbol breakage across macOS releases.

## Update (2026-12-21, plan 07-07): SPI now in use

Founder UAT of the 07-06 build showed the gaps: windows on other Spaces stayed unconfirmed (no element, no title
without Screen Recording) until visited, and switching to a fullscreen window did not work. Per this ADR's
trigger, two SPIs are now in use. Both live in `AltTab/AltTab/PrivateWindowAPI.swift` and are resolved at
runtime with `dlsym`:

- `_AXUIElementCreateWithRemoteToken` (`RemoteTokenWindowDiscovery`): builds AX elements for element IDs
  0..<1000 per app, keeps standard windows and dialogs, and stops after 0.1 s per app. It runs on the tracker
  worker inside deep scans (start, grant, app launch, Space change, wake), and only for apps whose CG rows include
  window-like rows that are neither AX-listed nor already confirmed. Effect: other-Space and fullscreen windows
  get an element and a title without being visited.
- `_SLPSSetFrontProcessWithOptions` + `SLPSPostEventRecordTo` (SkyLight), with `GetProcessForPID`
  (`SkyLightWindowFocus`): fronts one window by CGWindowID and makes it key, switching Space, fullscreen
  included. The switch module's system adapter (`SystemWindowControl.focusWindow`) tries it first; the AX raise
  follows.

Fallback: if a symbol is missing (`makeIfAvailable` returns nil) or SkyLight refuses, behaviour is the public one
described above (AX listing, CG liveness, raise and then activate). Outcome reporting is unchanged.

Risk accepted by the founder (personal app): a macOS release may remove or change these symbols. The
token and event-record byte layouts are unit-tested, so a layout change shows up in review, not in production.

## Credit
The private-API techniques follow alt-tab-macos (GPL-3.0); implemented independently, credited in the README.
