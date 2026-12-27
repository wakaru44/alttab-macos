# arch-deepen2: architecture review (improve-codebase-architecture, steps 1–2)

- Reviewed: HEAD `4de9272` (branch `evolve`), with hot spots `36968ea..4de9272` (Phase 7, 15 commits). The most-touched files were `PrivateWindowAPI` (6 commits), `WindowSwitcher` (5), `WindowTracker`, `SwitcherViewModel` and `AppDelegate` (4 each).
- Read first: `CONTEXT.md`, ADRs 0001–0004, `README.md`, and the previous review `ARCH-DEEPEN-2026-12-21.md`.
- HTML report: `/var/folders/j2/vt7s94p969xgbyxpp73q6th00000gn/T/architecture-review-20261227-154350.html`
- No interfaces are proposed (skill rule). Step 3 (grilling) belongs to the founder.

## Verdict: anything strong left?

**One Strong candidate is left, and it is small: N1.** Phase 7 completed C1–C5 from 2026-12-21. The window store, the switch, the observer lifecycle and the thumbnail module are now deep modules, and their tests cross their interfaces. The other candidates below are small locality gains or speculative. After N1, the best use of time is product work, not more architecture.

## C1–C7 from 2026-12-21

| # | Candidate | Status | Evidence at 4de9272 |
|---|---|---|---|
| C1 | Window store: finish the deepening | **done** | The `WindowStore` interface is `orderedWindows()` + `send(WindowEvent)` (ADR 0001). Enumeration, MRU and their mocks are deleted. Residue: N3. |
| C2 | Collapse the switcher session | **done** | Opening is a synchronous store read. The load queue and serialization tests are deleted. `SwitcherViewModel` is 145 lines. |
| C3 | Deepen the switch | **done** | `WindowSwitcher`: window in, `SwitchOutcome` out. The `WindowControlling` seam has two adapters (system, recording). Recency moves only on `.switched`. New gap: N1. |
| C4 | Pull out the AX observer lifecycle | **done** | `AppObservers`, with the `AXObserverRegistering` seam (two adapters). The tracker is now an adapter from notifications to events. |
| C5 | Thumbnail generation leak | **done** | The cache is private inside `WindowCapture`. The store reports dead windows (`onWindowsRemoved`). Capture is limited to `Placement.onCurrentSpace`. |
| C6 | One module owns Accessibility trust | open | `AXIsProcessTrusted` is still checked in `HotkeyManager` (2 s timer), `PermissionManager` (poll), `AccessibilityGate` and `SettingsWindow`. Speculative. |
| C7 | Hotkey → switcher pass-through | open | `HotkeyDelegate` now has 7 methods. The `endHotkeySession` closure remains. Speculative. |

## Candidates now

| # | Candidate | Strength | Dependency category | New? |
|---|---|---|---|---|
| N1 | The switch tells the store which window actually landed | **Strong** | in-process | new |
| N2 | One home for "which AX element is window W now" | Worth exploring | mock (AX + SPI) | new |
| N3 | The store reports what a send changed | Worth exploring | in-process | C1 residue |
| C6 | One module owns Accessibility trust | Speculative | mock | still open |
| C7 | Hotkey → switcher pass-through | Speculative | in-process | still open |

### N1 · The switch tells the store which window actually landed (Strong)
- **Files:** `WindowSwitcher.swift` (`currentID`, `raiseHealingStale`, `acquireElement`), `WindowSwitchTypes.swift` (`SwitchOutcome`), `SwitcherViewModel.swift:119`, `WindowTree.swift` (`switchConfirmed`, `upsert`, `removeWindow(matching:)`).
- **Problem:**
  - The switch resolves the window's current CGWindowID (fullscreen re-creation, unminimize; see `testFullscreenRecreatedWindow_…` and `testIDRefreshedAfterRestore`). It can also reacquire a fresh AX element.
  - `SwitchOutcome` carries neither. The session then sends `switchConfirmed(window.windowID)` with the **old** ID.
  - The AX focus notification then upserts the new ID with the same element, so the store can hold two nodes for one window. One is an old-ID ghost with the stale element.
  - The ghost ranks next to the real window until liveness runs. Liveness runs on open, but only after `activate()` has read the list.
- **Solution:** the outcome reports the landed window in the store's terms (current ID, current element). The store applies it as one event, so a changed ID moves the node to the new key instead of leaving a twin.
- **Wins:**
  - Locality: identity changes are recorded in one place.
  - Recency stays true after ID changes (ADR 0004).
  - No two nodes share one element.
  - Candidates are confirmed after their first switch.
  - A reducer test proves it: event sequence in, order out.
- **Prove it first** (per the evidence-only rule): write a failing reducer test with this sequence, then assert `orderedWindows`:
  1. `windowCreated(3)`
  2. `focused(8518)` with the same element
  3. `switchConfirmed(3)`

  Rekeying is not trimming, so ADR 0003 stands.

### N2 · One home for "which AX element is window W now" (Worth exploring)
- **Files:** `WindowFacts.swift` (`fact(for:)`, `discoverWindows`, deep trigger in `scan`), `SystemWindowControl.swift` (`acquireElement`, `windowID(of:)`), `PrivateWindowAPI.swift` (`RemoteTokenWindowDiscovery`), `WindowTree.swift` (`Membership.confirmed`).
- **Problem:**
  - The facts adapter and the control adapter each resolve a CGWindowID to an AX element. The facts adapter uses AX listing plus discovery. The control adapter uses AX listing, then focused/main, then discovery.
  - Each builds its own `RemoteTokenWindowDiscovery.makeIfAvailable()`, and a discovery pass costs up to 0.1 s per app.
  - A resolution fix (Steam/CEF, helper PIDs) has to land twice.
- **Solution:** one module owns element resolution and both adapters use it. Pairs with N1: the element the switch resolves reaches the store.
- **Wins:**
  - Locality: resolution bugs are fixed once.
  - One SPI instance; the SPI stays in its ADR 0002 file.
  - Leverage: scan and switch share one implementation.
- **ADR:** consistent with ADR 0002.

### N3 · The store reports what a send changed (Worth exploring)
- **Files:** `WindowStore.swift` (`send → pid_t?`, `onWindowsRemoved`, `snapshot`), `WindowTracker.swift:252-283`, `WindowTree.apply`.
- **Problem:** one send has three outputs:
  - a returned rescan pid;
  - a removed-IDs callback;
  - the tracker diffing `orderedWindows()` before and after each scan for the log.

  The tracker also infers Membership from `WindowInfo.axElement` to build its `confirmed` set, which reaches past the interface.
- **Solution:** the store reports what each send changed. The tracker stops reading the store around its own sends.
- **Wins:**
  - One report replaces three channels.
  - Membership stays inside the store.
  - Tests assert the change report.

### C6 · One module owns Accessibility trust (Speculative, still open)
- **Problem:** four modules check TCC trust on their own schedules.
- **Solution:** merge the gate and the permission manager.
- **Assessment:** low leverage for window correctness.

### C7 · Hotkey → switcher pass-through (Speculative, still open)
- **Assessment:** the deletion test moves code to another module; it does not concentrate. Leave it unless the session gains states.

## Checked and cleared

- **Switch rounds** (`WindowSwitcher`, 5 of 15 Phase 7 commits): a deep module with a small interface and ~560 lines of implementation. The tests already cross the right seam (`switchNow` + `RecordingWindowControl`). The complexity belongs to the problem: Spaces, fullscreen, re-presses. Pulling a pure step function out would add a seam without locality.
- **Diagnostics on the switch seam** (`inputContext`, `elementPID`): minor width on a real seam. The log is the main runtime evidence; keep it.
- **Reconcile rules** (`WindowTree.reconcile`, `candidateRejection`): one home and heavily tested. ADR 0003 holds. The facts adapter and the logs call the same static admission rule; the rule is shared, not duplicated.
- **Doc drift (not architecture):** `README.md` still says "Only windows on the current Space are listed" and "23 source files, 200 unit and integration tests".

## ADR conflicts

None. N1 follows ADR 0004 (recency moves only on a confirmed switch or a real focus event) and ADR 0003 (rekeying is not removal on absence). N2 keeps the SPI where ADR 0002 says.

## Top recommendation

**N1.** It is the only remaining gap that touches the core value: a correct window model and reliable switching. It is in-process and small, and a failing reducer test can prove it before any change.

## Method note

The codebase is about 4.6k production lines in 33 files. I read the Phase 7 hot spots directly. I did not use Explore agents. I made no code edits, no git writes, no builds and no app launch.
