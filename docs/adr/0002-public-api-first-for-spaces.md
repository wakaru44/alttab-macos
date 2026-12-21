# 0002. Public API first for Spaces

Status: accepted (2026-12-21)

## Context
Windows on other Spaces are not listed by AX. The usual fix is private SPI, which can break on any macOS update.

## Decision
Use public API only: AX for membership, `CGWindowListCopyWindowInfo` with `.optionAll` for liveness, and a cached `AXUIElement` per confirmed window. Private SPI (`_AXUIElementCreateWithRemoteToken`, `_SLPSSetFrontProcessWithOptions`) is added only if real use shows gaps.

## Consequence
- Known gap: a window on another Space that existed before AltTab launched may only activate its app until it has been visited once.
- No private-symbol breakage across macOS releases.
