# 08-07 stale-element: a child element replaced the window's element

A switch from Herdr to a Chrome window on another Space ended appOnly; pressing again about 2 s later switched.

- Provenance: `reconstructed` with `fixture.py from-event-log --facts`. The two switch lines (2026-12-29 11:15:04,
  `appOnly`, and 11:15:07, `switched`) and their logged element tokens come from the founder's event log. The AX
  `fact` answer and the window's checkpoint element (`e1573`) come from a saved trace of the same app run
  (`2026-12-29T10-26-30Z-hang`), so the tokens are the same. Timings are whole seconds from the log. App
  activations and switcher-opened inputs are not lifted: the log does not have their answers.
- macOS: 26.7.3 (founder's Mac, two displays). Build 47bd9d7 Debug.
- What macOS answers: Chrome posts `titleChanged` for a child element (`e12807`, the page title, shorter than the
  window title). The AX window-ID call on that child returns the parent window, 51420. Raising the child does
  not move the Space (`appOnly`). Raising the window element `e1573` does (`switched`).
- Expected: the store keeps `e1573` for 51420. At both requests it holds `e1573`, never the child. The outcomes are
  the ones macOS gave for the element each recorded request used.
- Fix: `WindowTree.upsert(_:replacesElement:)`. A window-created or window-changed fact never replaces a confirmed
  window's different element. Focus answers and scans still do. With the old rule the store held `e12807` at
  both requests.

Regenerate (local log and trace, not committed):

```
uv run --no-project python scripts/fixture.py from-event-log --log <events.log> --name 08-07-stale-child-element \
  --match '^2026-12-29T11:15:0[78]Z switch 51420 ' --facts <2026-12-29T10-26-30Z-hang.jsonl.gz> --since 20 --keep-docs
```
