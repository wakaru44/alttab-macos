# Phase 7 switch corpus (reconstructed)

The founder's Phase 7 event logs (07-08 to 07-12) are gone; `/tmp/alttab-events.log` started on 2026-12-27; since 08-10 the Debug app writes
`~/Library/Logs/AltTab/events.log`.
Each `.log` here holds switch lines written in the exact format `WindowSwitcher` logs, rebuilt from the 07-08,
07-09, 07-11 and 07-12 summaries, `07-11-switch-table.txt` (IDs, Spaces, outcomes, landing times) and the code.
Timings and the samples between log steps are reconstructed, not observed.
`make fixture-corpus` lifts each one into `AltTab/AltTabTests/Fixtures/<name>/` with `fixture.py from-event-log`,
then the hand-edited `expect.json` and `README.md` of each fixture are kept (`--keep-docs`).
