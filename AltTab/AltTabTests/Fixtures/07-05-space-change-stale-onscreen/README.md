# 07-05: other-Space windows vanished after a Space switch

After switching Spaces, the switcher listed only the current Space's windows plus minimized and hidden ones; every window of the Space just left was gone.

- Provenance: `reconstructed`, written by hand from `.planning/phases/07-window-tree/07-05-SUMMARY.md` (root cause and evidence). The stale on-screen bit was inferred there from the symptom and the code, not observed live. A recorded trace (08-02) replaces this when the founder's machine shows the transition.
- macOS: unknown (founder's machine, 2026-12, macOS 26). No Space SPI answers: placement falls back to CG's on-screen bit, as before 07-12.
- What macOS answered: Space 1 holds TextEdit 11, 12 and Chrome 21. At the Space change (t = 10 s) AX already lists only Space 2 (Chrome 22; TextEdit none), while CG still reports 11, 12, 21 on screen. One second later (settle scan) CG reports them off screen.
- Expected: no window of Space 1 is removed at any point (`never_removed`), and after the settle scan 11, 12, 21 are `elsewhere`, 22 `onCurrentSpace`.
- Fix: 07-05 (`WindowTree.reconcile` rule 2: a confirmed window leaves only when CG no longer has its ID; settle rescan 1 s after a Space change). With the old rule 2 back, the first scan removes 11, 12 and 21 and the settle scan re-admits them as candidates: `never_removed` fails.
