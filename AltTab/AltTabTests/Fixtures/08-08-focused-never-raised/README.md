# 08-08 focused, never raised: a Chrome window on another Space that had no AX element

20 s after launch, a switch from Herdr to a Chrome window on another Space ended appOnly: Chrome came forward, the Space did not move.

- Provenance: `recorded` (1.0 (1) Debug, commit 0d76968), the auto-saved trace `2026-12-29T12-37-37Z-appOnly`, from
  app start to the failed report. macOS 26.7.3, Mac14,6, two displays.
- Not recorded in this trace: three answers marked `after`. The failed run never raised the window, so the trace
  cannot say what a raise does. Replay serves them only once our code makes the named call; the old code never does
  and replays only what was recorded.
  - `acquireElement` -> `e23` (after make-key) is inferred. The trace shows Chrome reporting 53732 as its focused
    window and macOS resolving `e23` to 53732 before that; the adapter looks at the focused window.
  - `raise` of `e23` -> true, and the landing 469 ms later, are lifted from the event log: the 13:58:32 switch to the
    same window, with the same element, in the same app run.
- What macOS answers: remote-token discovery finds no Chrome window, twice at start and once in the fallback rescan. The
  SkyLight front and make-key focus 53732 inside Chrome, but its Space (2216) does not show.
- Expected: `switched`, writes front, make-key, raise. One synthetic click, no app reopen.
- Fix: `WindowSwitcher.elementless` acquires and raises the window as soon as the app reports it focused. Before the
  fix: `appOnly`, writes front, make-key, reopen.
- The recorded focus change to 55316 after the reopen is still replayed, so the final recency is not asserted.

Regenerate (local log and trace, not committed):

```
uv run --no-project python scripts/fixture.py import --trace <2026-12-29T12-37-37Z-appOnly.jsonl.gz> \
  --name 08-08-focused-never-raised --raise-log <events.log> \
  --raise-match '^2026-12-29T13:58:32Z switch 53732 ' --keep-docs
```
