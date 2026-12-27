# 07-08: switching to a fullscreen window that macOS re-created under a new ID

Switching to a Chrome window that had gone fullscreen landed on the wrong window or stayed put; the founder's log showed Chrome 8421 removed and 8518 added during the fullscreen transition.

- Provenance: `reconstructed` from one switch line in `scripts/corpus/07-08-fullscreen-recreated-id.log`, rebuilt from `.planning/phases/07-window-tree/07-08-SUMMARY.md` ("Stale window IDs", `id 3->8518` in the log) and 07-12 item 9 (N1). Control answers only; timings reconstructed.
- macOS: 26 (founder's machine, two displays, 2026-12-21).
- What macOS answers: the store still lists 8421 with its AX element; the element now reports ID 8518 (fullscreen Space 1500, cross-Space); SkyLight front and make-key return 0; the window is seen focused on screen at +520 ms.
- Expected: the switch focuses 8518 and is `switched`; the store rekeys 8421 to 8518 (no twin, no stale 8421) and fronts it.
- Fix: 07-08 (switch re-reads the element's current ID) and 07-12 item 9 (`SwitchReport` carries the landed ID; `recordSwitch` sends `.switchLanded(requested:landed:element:)`). Mutation: `recordSwitch` sending the requested ID as landed leaves 8421 at the head and 8518 absent.
