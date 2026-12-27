# 07-12 #7: a covered window reported as switched

The target window became focused but another app's window still covered it; AltTab re-raised once and then reported success on the next sample, still covered.

- Provenance: `reconstructed` from one switch line in `scripts/corpus/07-12-covered-after-raise.log`, rebuilt from `.planning/phases/07-window-tree/07-12-SUMMARY.md` (Codex major 7). Control answers only; timings reconstructed.
- macOS: 26 (founder's machine, 2026-12-26).
- What macOS answers: VS Code 5426 on the current Space; the first sample after the round shows it focused, front and on screen but covered; after one re-raise the next sample shows it uncovered.
- Expected: `switched` only after an uncovered sample; writes front, make-key, raise, then the one re-raise.
- Fix: 07-12 major 7 (one re-raise, then an uncovered sample is required). Mutation: accepting a covered landing reports `switched` without the re-raise.
