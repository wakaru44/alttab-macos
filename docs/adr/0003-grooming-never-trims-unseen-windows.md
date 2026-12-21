# 0003. Grooming never trims unseen windows

Status: accepted (2026-12-21)

## Context
AX lists only the current Space, so a window missing from AX is not necessarily gone. Trimming on absence made other-Space windows vanish.

## Decision
Remove a window only when (a) the window server no longer knows its ID, or (b) it is on screen on the current Space and AX does not list it. Off-screen windows stay while CG says alive. A failed or empty liveness result is ignored. No timers; liveness runs on open, and full scans run on events.

## Consequence
- Other-Space and minimized windows survive until really closed.
- A closed window can linger until the next liveness check (on open).
- No periodic polling cost.
