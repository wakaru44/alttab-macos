# 07-11/07-12 case 1: Chrome 6476 on another Space of the second display

Switching to Chrome window 6476 on Space 1459 (second display) failed on the first press 11 times out of 14; a fresh press about 0.5 s later always landed.

- Provenance: `reconstructed` from one switch line in `scripts/corpus/07-11-cross-space-round-two.log`, rebuilt from `.planning/phases/07-window-tree/07-11-SUMMARY.md`, `07-11-switch-table.txt` (14:47:47 and 14:47:49: Chrome front, 6476 not focused, landing ~470-550 ms) and 07-12 item 2. Control answers only; the round-2 landing is the reconstruction of "a fresh attempt ~0.5 s later lands".
- macOS: 26 (founder's machine, two displays: Space 8 on the first, 11 visible and 1459 hidden on the second).
- What macOS answers: round 1 makes 6476 key without moving the Space (no Space move by 300 ms); round 2 starts at once and the Space animation lands the window at +833 ms.
- Expected: `switched` in two rounds; writes front, make-key, raise twice (no origin repair: Chrome is already the front app).
- Fix: 07-11 (early round: no Space move by 300 ms starts the next round now) and 07-12 item 2 (upstream round order, fresh observation). Mutation: without the early round, round 1 waits and lands in one round, so the writes differ.
