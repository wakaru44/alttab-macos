# 0005. Record and replay macOS behaviour at the seams

Status: accepted (2026-12-27)

## Context
AltTab depends on undocumented and changing macOS behaviour (AX, CGWindowList, CGS Spaces, SkyLight). Every Phase 7 bug was OS behaviour that hand-written mocks never reproduced, and the next macOS release can change any of it.

## Decision
Record what macOS answers at the system seams (facts, window control, AX observers, notifications) in Debug builds, and replay those traces as committed fixtures through the real store, tracker and switcher. Fixtures assert outcomes (call order only for the switch sequence). Titles are redacted, bundle IDs kept; raw traces stay local. Live canary tests check our macOS assumptions against the running system, versioned per macOS release, opt-in and tagged (run before a release or on key changes). Every reported failure becomes a fixture before it is fixed.

## Consequence
- An OS change shows up as failing canaries and fixtures instead of user-visible breakage.
- Debug builds carry a recorder; Release builds carry none.
- Fixtures add review weight to the repo; they must stay trimmed and redacted.
