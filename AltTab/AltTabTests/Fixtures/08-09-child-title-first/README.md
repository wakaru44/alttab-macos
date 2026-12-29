# 08-09 child title first: a page's title change confirmed a new Chrome window with the wrong element

Chrome opened a window, and the store gave it the element of the page inside it instead of its own.

- Provenance: `recorded` (Debug build, 2026-12-29), one moment of the auto-saved trace `2026-12-29T14-43-37Z-hang`,
  cut at lines 45057-45058. Inputs after line 45058 are left out: 2 ms later a focus change with the window's own
  element repaired the store, which hid the bug. The same order was recorded on 2026-12-27 (window 50555).
- What macOS answers: for new window 59839, Chrome sends `titleChanged` for `e5072` first, then `windowCreated` for
  `e5073`. Both elements resolve to window ID 59839. `e5073` is the window: it is the one focused next, and its
  destruction later ends the window.
- Expected: the store holds `e5073` for 59839.
- Fix: a title change confirms or adds a window only when its element was checked to be a window. This trace is older
  than that check, so its title changes count as unchecked. Before the fix the store held `e5072`, and
  `windowCreated` could not replace it.

Regenerate (local trace, not committed):

```
uv run --no-project python scripts/fixture.py import --trace <2026-12-29T14-43-37Z-hang.jsonl.gz> \
  --name 08-09-child-title-first --from-seq 45057 --inputs-until 45058 --keep-docs
```
