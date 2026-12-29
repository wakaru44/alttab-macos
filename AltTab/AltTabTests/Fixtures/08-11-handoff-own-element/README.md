# 08-11 handoff: the switcher must get the window's own element from the session

The first failed switch of 08-07 again, this time through the production session: which element the switcher is given decides whether the switch lands.

- Provenance: `reconstructed` like `08-07-stale-child-element`: the switch line of 2026-12-29 11:15:04 (`appOnly`), its
  AX inputs and the checkpoint element from a saved trace of the same app run.
- The recorded request used `e12807`, a child element. The store holds `e1573`, the window. They differ, and only a raise
  of `e1573` can complete the switch: that landing is lifted from the switch at 11:15:07, which used `e1573`, and is
  served only after a raise of `e1573` (`after: raise:e1573`).
- Expected: the session hands over `e1573`, placement `elsewhere`, and the switch lands.
- What it guards: `SwitcherViewModel` to `WindowSwitcher`. Handing over another element or none ends without a landing.
- `08-07-stale-child-element` keeps `"requests": "recorded"`: it shows what macOS did with the child element.

Regenerate (local log and trace, not committed):

```
uv run --no-project python scripts/fixture.py from-event-log --log <events.log> --name 08-11-handoff-own-element \
  --match '^2026-12-29T11:15:07Z switch 51420 ' --facts <2026-12-29T10-26-30Z-hang.jsonl.gz> --since 20 \
  --own-element-match '^2026-12-29T11:15:08Z switch 51420 ' --keep-docs
```
