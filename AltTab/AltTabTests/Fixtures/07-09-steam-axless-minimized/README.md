# 07-09 H27: a minimized Steam window that AX cannot see

Steam (CEF) exposes no AX windows. Its minimized window was listed from CGWindowList only, and switching to it did nothing.

- Provenance: `reconstructed` from one switch line in `scripts/corpus/07-09-steam-axless-minimized.log`, rebuilt from `.planning/phases/07-window-tree/07-09-SUMMARY.md` (AX-less window, step 5) and UAT H27. Control answers only; timings reconstructed. The fallback's tracker rescan is answered "CG failed" (the log holds no facts), so it sends nothing to the store.
- macOS: 26 (founder's machine, 2026-12-21).
- What macOS answers: no element can be acquired for 7300; the short exact SkyLight attempt (600 ms) never shows it; reopening the app (Dock-click semantics) brings Steam forward and its window on screen, but AX never reports a focused window.
- Expected: `appOnly` (the exact window cannot be verified), writes front, make-key, reopen.
- Fix: 07-09 (AX-less path: one short exact attempt, then reopen the app, deep rescan, `appOnly` unless verified). Mutation: dropping the reopen fallback ends `unverified` with no reopen.
