# 0003. Grooming never trims unseen windows

Status: accepted (2026-12-21), amended same day after founder UAT (07-05)

## Context
AX lists only the current Space, so a window missing from AX is not necessarily gone. Trimming on absence made other-Space windows vanish.

## Decision
Remove a confirmed window (once seen in AX) only when the window server no longer knows its ID. (Amended: the earlier rule (b), "on screen and AX does not list it", fired during Space transitions and deleted the windows of the Space just left.) A CG-only candidate is admitted only if it looks like a real window (layer 0, size, alpha, and a title when CG provides names); one settle rescan follows a Space change or wake. Off-screen windows stay while CG says alive. A failed or empty liveness result is ignored. No timers; liveness runs on open, and full scans run on events.

## Consequence
- Other-Space and minimized windows survive until really closed.
- A closed window can linger until the next liveness check (on open).
- No periodic polling cost.
