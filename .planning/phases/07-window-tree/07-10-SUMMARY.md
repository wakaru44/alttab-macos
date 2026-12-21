---
phase: 07-window-tree
plan: 10
subsystem: switch (SkyLight make-key)
tags: [make-key, event-records, upstream-alignment]
dependency_graph:
  requires: [07-09]
  provides: [WindowFocusEvent]
key_files:
  created:
    - AltTab/AltTab/WindowFocusEvent.swift
    - AltTab/AltTabTests/Services/WindowFocusEventTests.swift
  modified:
    - AltTab/AltTab/PrivateWindowAPI.swift (SkyLightWindowFocus posts WindowFocusEvent records; old Hammerspoon records removed)
    - AltTab/AltTabTests/Services/WindowSwitcherTests.swift (old layout test removed)
metrics:
  tests: 283 -> 291 (all green)
  coverage: 76.11% (2272/2985), minimum 60%
  analyze, lint (0), Release build (0 warnings): green
---

# 07-10 Summary: make-key event records aligned with upstream

The make-key records now follow alt-tab-macos `WindowFocusEvent` and `WindowFocusEventSpecs.md` (local copies in
`.planning/foreman/work/codex-switch/upstream/`).

| Field | Before (Hammerspoon layout) | Now (upstream) |
|---|---|---|
| Buffer | 0xF8 bytes | 0x100 zero-filled bytes, declared length 0xF8 at 0x04 (WindowServer on 14.7.4+ reads past it) |
| Event type 0x08 | 1 then 2 | 1 (down) then 2 (up), always both |
| Global location 0x10 | zero (the screen origin) | (300000, 300000), finite and off content |
| Window location 0x20 | 0xFF fill (NaN) | (300000, 300000), finite and off content |
| Flag 0x3A | 0x10 | 0x10 |
| Window ID 0x3C | UInt32 LE | UInt32 LE (no truncation) |
| Button mask 0xC4 | absent | left button sampled once, kept on both edges |
| Edges | built separately | identical except the type |

The rest is unchanged: `_SLPSSetFrontProcessWithOptions(wid, 0x200)`, then the down/up records, then AXRaise.
The left-button state is sampled once per focus and still appears in the switch log.

Tests: all eight expectations of upstream `WindowFocusEventTests` are ported against our API, plus one test of
`post`'s ordered results.

Licence: alt-tab-macos is GPL-3.0. This repo's headers say MIT. The layout is implemented from the spec, which
describes an interop byte format, rather than copying the upstream file, and the test expectations were rewritten
the same way. The founder should decide whether that is enough for a personal app that is never distributed.
