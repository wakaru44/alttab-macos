# 07-12 #3: a window on a hidden Space shown as on the current Space

Chrome 6476 sits on Space 1459, which is hidden on the second display (Space 11 is visible there, Space 8 on the first). CG still reports 6476 as on screen, so the switcher placed it on the current Space and treated switches to it as same-Space.

- Provenance: `reconstructed`, written by hand from `.planning/phases/07-window-tree/07-12-SUMMARY.md` (Codex major 3) and the reducer test `testHiddenSpaceWithStaleOnScreenBit_isElsewhere`. The checkpoint starts with the stale placement (`onCurrentSpace`), as the pre-fix store had it.
- macOS: 26 (founder's machine, two displays, 2026-12-26). Not observed live in this form.
- What macOS answers: switcher open at 1 s (liveness: both IDs alive; Space snapshot: visible 8 and 11, 6476 on 1459, 12261 on 8); Space change at 3 s and settle at 4 s (CG: both rows `onScreen: true`; AX lists only 12261; same snapshot).
- Expected: 6476 `elsewhere`, 12261 `onCurrentSpace`, nothing removed.
- Fix: 07-12 major 3, placement from Space membership (`SpaceSnapshot`, `WindowTree.applySpaces`); the CG bit is only the fallback for unknown membership. Mutations: liveness that ignores the snapshot, or a scan that lets the CG bit win, both leave 6476 `onCurrentSpace`.
