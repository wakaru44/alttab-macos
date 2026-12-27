# 07-09: a switch reported as done when only the app came forward

Switching to a VS Code window on another Space moved keyboard focus but not the display; AltTab still reported the switch as done (and moved it to the front of the recency order).

- Provenance: `reconstructed` from one switch line in `scripts/corpus/07-09-false-success-after-spi.log`, rebuilt from `.planning/phases/07-window-tree/07-09-SUMMARY.md` ("False success") and the 07-11 round timings. Control answers only; timings reconstructed.
- macOS: 26 (founder's machine, two displays, 2026-12-21).
- What macOS answers: SkyLight runs (code 0) in both rounds; VS Code becomes the front app with 5426 as its focused window, but 5426 never appears on screen (its Space 7 stays hidden; visible 5 and 11).
- Expected: `appOnly` after two rounds (early second round at ~330 ms), never `switched`; writes front, make-key, raise, origin repair, then front, make-key, raise.
- Fix: 07-09 (only an observed landing is `switched`: front app, exact focused window, on screen, Space visible). Mutation: a landing that ignores "on screen" reports `switched` at the first sample.
