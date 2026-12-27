# 07-12 #4: a superseded switch kept writing

The founder pressed for Slack 328 (another Space), then quickly for Chrome 12261 (current Space). The older switch kept polling and could still front or report its window after the newer request.

- Provenance: `reconstructed` from two switch lines in `scripts/corpus/07-12-superseded-write.log`, rebuilt from `07-11-switch-table.txt` (13:02:37: 328 superseded, 12261 switched) and `.planning/phases/07-window-tree/07-12-SUMMARY.md` (Codex major 4). Control answers only; the 150 ms gap is reconstructed. The newer request arrives while the older switch sleeps between samples (replay delivers inputs during a lane's sleep, as main does in the app).
- macOS: 26 (founder's machine, two displays, 2026-12-22).
- Expected: 328 `superseded` with only its first-round writes (front, make-key, raise, origin repair); 12261 `switched` (front, make-key, raise) and at the head of the recency order.
- Fix: 07-12 major 4 (ticket checked at entry, after blocking reads, before each write and after every sample). Mutation: a ticket check that always passes lets 328 run to its own outcome.
