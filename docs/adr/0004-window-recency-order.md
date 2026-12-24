# 0004. Window recency order

Status: accepted (2026-12-21)

## Context
Users expect Option+Tab to mean "the window I used before", across apps, Spaces and minimize or hide states.

## Decision
Keep one global recency list of windows across apps. Per-app order is derived from it. Minimized windows sort last; hidden and other-Space windows are ordered like visible ones. Recency changes only on a successful switch (`switchConfirmed`) or a real focus event.

## Consequence
- Scans, liveness and Placement changes never reorder; new windows are appended in CG z-order.
- Minimized windows are listed last whatever their recency.
