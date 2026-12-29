# Replay harness

Replays a trace (`Fixtures/<slug>/trace.jsonl[.gz]`) through the real store, tracker, switcher session and switcher.
Recorded answers stand in for macOS. Fixture tool: `scripts/fixture.py`. Decision: `docs/adr/0005`.

## Limits

- **A scan runs in one piece.** Replay gives the final store of a scan that a liveness pass overtook, not the interleaving.
  `WindowTrackerTests` (`testLateScan_*`, `testScanStraddledByLiveness_*`) holds a real scan open for that.
- **A trace can start too late.** Work in flight at its first checkpoint is not replayed. The recorder and the fixture tool
  prefer a checkpoint with none, but a short trace may have only a busy one.
- **An open switcher is not in a checkpoint.** If the trace starts between opening the switcher and the request, replay reads
  the window list at the request, so it can hold newer elements than the app used. The recorder has no input for closing the
  switcher without a switch (Esc), so it cannot tell an open session from an abandoned one.
- **Reactions can cross attempts in one corner.** Synthetic answers (a raise that lands) are matched by window, element and
  virtual time. If a notification falls between a second request to the same window and its recorded `isRunning` answer,
  the second attempt can reuse the first attempt's landing. No committed fixture has that shape (Codex review 3, minor 1).
- `fixture.py import` warns about the last two and writes them into the fixture's README. A saved trace replayed directly
  (`ALTTAB_REPLAY_TRACE`) gives no warning.
