# AltTab domain glossary

**Product:** a personal macOS *window* switcher (not an app switcher). It is never distributed or signed for release. Decisions live in [docs/adr/](docs/adr/README.md).

Terms use the names in code.

- **Window:** one switchable window, identified by its `CGWindowID`. Stored as a `WindowNode`.
- **App:** one running regular app (`pid`, `AppFact`). Parent of its windows.
- **Recency:** one global order of windows across apps, most recently focused first. See [ADR 0004](docs/adr/0004-window-recency-order.md).
- **Session:** one Option+Tab, from the press until Option is released, Esc is pressed or a window is clicked.
- **Switch:** bringing the chosen window to the front. It is **committed** when Option was released before the list was shown.
- **Store:** AltTab's own window model: `WindowTree` (apps, windows) plus recency. Changed only by `WindowEvent`s ([ADR 0001](docs/adr/0001-window-store-events-as-data.md)).
- **Fact / Scan:** what the system (AX, CG) says at one moment: `AppFact`, `AXWindowFact`, `CGWindowFact`. A `SystemScan` (per-app `AppScan`) is a set of facts.
- **Reconcile (groom):** applying a scan to the Store: dead windows are dropped, new ones admitted. Never trims unseen windows ([ADR 0003](docs/adr/0003-grooming-never-trims-unseen-windows.md)).
- **Liveness:** whether the window server still knows a window ID (`WindowEvent.alive`, CG `.optionAll`).
- **Membership:** `confirmed(AXUIElement)` (seen in AX, switchable) or `candidate` (seen only in CG, e.g. on another Space).
- **Placement:** where a window is now: `onCurrentSpace`, `minimized`, `appHidden` or `elsewhere` (another Space).
- **Generation:** a counter that discards late async results (tracker, session, thumbnails).

Space handling: [ADR 0002](docs/adr/0002-public-api-first-for-spaces.md).
