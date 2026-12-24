# arch-deepen — architecture review (improve-codebase-architecture, steps 1–2)

- Reviewed: committed code at `1787b22` (extracted read-only to `src/`), hot spots `abd05f7..1787b22`.
- Also judged: Phase 7 design (`07-CONTEXT.md`, `07-DESIGN-REVIEW.md`), cross-checked against the working-tree `WindowTree.swift`.
- HTML report: `/var/folders/j2/vt7s94p969xgbyxpp73q6th00000gn/T/architecture-review-20261221-183248.html`
- No interfaces proposed (skill rule). Step 3 (grilling) belongs to the foreman and the founder.

## Verdict: are the improvements so far good enough?

**As fixes, yes. As architecture, not yet.**

- Phase 6 made one real deepening: `HotkeyStateMachine` is pure, has a small interface and is tested at that interface. It made one real seam: `WindowSnapshotting` has two adapters (ScreenCaptureKit and a stub).
- The window model stayed shallow and split in three modules (`WindowEnumerationService`, `MRUTracker`, `WindowTracker`). The switcher module paid for that: about 140 lines of load queue, committed switches, replayed cycles and session tokens in `SwitcherViewModel`, plus 10 serialization tests. They exist only because enumeration is slow and runs off main.
- Phase 7's `WindowStore` is the right deepening. It is good enough only if two more changes come with it. 07-03 must collapse the switcher session that the store makes unnecessary (C2). The store's interface must take events, not a closure (C1).

## Candidates

| # | Candidate | Strength | Dependency category | Relation to Phase 7 |
|---|---|---|---|---|
| C1 | Window store: finish the deepening | **Strong** | in-process | judges and improves it |
| C2 | Collapse the switcher session once the store is memory-only | **Strong** | in-process | improves §8 |
| C3 | Deepen the switch: activation decides from placement and reports the outcome | Worth exploring | ports & adapters | extends §9 |
| C4 | Pull the AX observer lifecycle out of the tracker | Worth exploring | local-substitutable | before 07-02 grows the tracker |
| C5 | Thumbnail cache: stop leaking the generation across the seam | Worth exploring | in-process | small hook from the store |
| C6 | One module owns Accessibility trust | Speculative | mock | none |
| C7 | Hotkey → switcher pass-through | Speculative | in-process | revisit after C2 |

### C1 · Window store: finish the deepening (Strong)
- **Files:** `WindowEnumerationService.swift`, `MRUTracker.swift`, `WindowTracker.swift`, `Protocols.swift` (`WindowEnumerating`, `MRUTracking`). Planned: `WindowTree.swift`, `WindowFacts.swift`, and `WindowStore` (07-02).
- **Problem:** Window identity, liveness and recency are split across three shallow modules. Recency is pruned to whatever one on-screen scan returned, so windows on other Spaces, windows of hidden apps and fullscreen windows disappear.
- **Solution:** Do Phase 7 as designed, with these additions:
  - Take events as data at the store's seam (A3). The drafted `update(_ body: (inout WindowTree) -> Void)` lets every caller reach past the interface.
  - Drop `reordered(_:)` once C2 lands; it exists only for the async load.
  - Let the store, not the keep-set of each open, tell the thumbnail module which windows died.
- **Working tree:** A1 (one edge) and A2 (`Membership`, `Placement`) have already landed. Mutations are still separate methods. A3 must arrive at the store's seam in 07-02. Otherwise the tracker becomes a second module that knows the reducer's rules.
- **Wins:**
  - Locality: identity, liveness and recency live in one module.
  - The interface is the test surface: event sequences go in, ordered windows come out.
  - Two protocols, two modules and their mocks are deleted.
  - The hotkey path does no IPC.

### C2 · Collapse the switcher session once the store is memory-only (Strong)
- **Files:** `SwitcherViewModel.swift` (`Load`, `committed`, `loading`, `didCollect`, `drain`, `commit`), `SwitcherViewModelSerializationTests.swift`, `MockWindowEnumerator`, `MockMRUTracker`.
- **Problem:** 07-CONTEXT §8 keeps the session token and the committed-switch queue "unchanged". That machinery compensates for a slow, shallow enumeration. Once reads are memory-only, it stays behind as dead weight.
- **Solution:** In 07-03, make opening the switcher a synchronous store read. Delete the load queue, the replayed cycles and the background executor. Keep only the token that guards late thumbnails.
- **Wins:**
  - The interface shrinks: no "loading" state.
  - About 140 lines and 10 serialization tests are deleted.
  - Locality: ordering rules live only in the store.
  - Tests go straight from activate to state, with no executors.

### C3 · Deepen the switch (Worth exploring)
- **Files:** `WindowActivator.swift`, `AccessibilityService.swift`, `AccessibilityProviding` (9 methods that map one-to-one to AX C calls), `WindowActivatorTests.swift`, `MockAccessibilityService.swift`.
- **Problem:**
  - Activation looks up the AX element by ID twice per switch.
  - It ignores every AX result.
  - The switcher calls `promoteToFront` whether or not the switch happened.
  - Tests assert the order of AX calls through the mock, which tests past the interface.
- **Solution:**
  - One switch module reads the store's `Placement` and `Membership`, owns the whole §9 sequence and returns an outcome.
  - The store records focus from that outcome.
  - The AX write side sits behind a seam with two adapters: system and recording.
- **Wins:**
  - Tests assert the outcome, not AX call order.
  - Leverage: one switch handles every placement.
  - Recency stays true when a switch fails.
  - The mock shrinks: it needs no element maps.

### C4 · Pull the AX observer lifecycle out of the tracker (Worth exploring)
- **Files:** `WindowTracker.swift` (310 lines), `WindowTrackerLifecycleTests.swift` (29 tests, 352 lines), `MockAXObserverRegistrar`.
- **Problem:** The tracker mixes two concerns:
  - keeping AX observers alive per app: the table, the pending set, the generation, worker/main hops and stale discard;
  - turning notifications into window changes.

  07-02 adds five more notifications plus scans to that same class.
- **Solution:** One module owns the observer lifecycle (apps to observe go in, notifications come out). The tracker shrinks to an adapter that turns system notifications into store events (C1).
- **Wins:**
  - Locality: the threading races live in one module.
  - Tracker tests become event tables.
  - 07-02 adds notifications, not states.

### C5 · Thumbnail cache: stop leaking the generation (Worth exploring)
- **Files:** `WindowCapture.swift`, `ThumbnailRepository.swift`, `ThumbnailCaching` (5 methods), `MockThumbnailCache`.
- **Problem:** The invariant "only the newest capture may write" is split between capture and cache. `ThumbnailCaching` has one production adapter, so its seam is hypothetical.
- **Solution:**
  - Fold the cache into the thumbnail module.
  - Keep the snapshotter seam: it is real, with two adapters.
  - After Phase 7, choose which windows to capture by switching on `Placement`. Today only `isMinimized` is skipped, so windows on other Spaces and windows of hidden apps will reach ScreenCaptureKit.
- **Wins:**
  - The invariant has one home.
  - One protocol and one mock are deleted.
  - Tests stay at the snapshotter seam.

### C6 · One module owns Accessibility trust (Speculative)
- **Files:** `PermissionManager`, `AccessibilityGate`, `HotkeyManager` (its 2 s timer checks `AXIsProcessTrusted`), `SettingsWindow`.
- **Problem:** Four modules ask TCC on their own schedules.
- **Solution:** Merge the permission manager and the gate. The event tap and the tracker react only to its grant.
- **Assessment:** Low leverage for window correctness.

### C7 · Hotkey → switcher pass-through (Speculative)
- **Files:** `HotkeyManager.swift` (dispatch), `HotkeyDelegate` (6 methods), `SwitcherController.swift`, `SwitcherViewModel.swift`.
- **Problem:**
  - Three modules translate the same six actions: `HotkeyAction` → delegate → controller → view model.
  - Two state machines describe one session.
  - The click path resets the hotkey machine through an injected closure.
- **Solution:** Revisit after C2. If the switcher becomes synchronous, the delegate layer may collapse to passing `HotkeyAction` through.

## Top recommendation

**C2, on top of C1.** Phase 7 already pays for the window store. Folding the session collapse into 07-03 takes the deletion that the store makes possible. It is the largest locality gain for the least new design, and it stops the switcher's async queue from outliving the reason it exists.

## Domain terms for a future CONTEXT.md

No CONTEXT.md or `docs/adr` exists yet. These are the terms the code already uses or the candidates need:

- **Window:** one switchable window, identified by its CGWindowID.
- **App:** one running regular app (pid); the parent of its windows.
- **Recency:** one global order of windows, most recently focused first.
- **Session:** one Option+Tab, from the press until Option is released, Esc is pressed or a window is clicked.
- **Switch:** bringing the chosen window to the front. A switch is **committed** when Option was released before the list was shown.
- **Store:** AltTab's own window model (tree and recency).
- **Fact / Scan:** what the system (AX, CG) says at one moment. A scan is a set of facts.
- **Reconcile (groom):** applying a scan to the store: dead windows are dropped, new ones are admitted.
- **Membership:** confirmed (seen in AX) or candidate (seen only in CG).
- **Placement:** on the current Space, minimized, app hidden, or elsewhere.
- **Generation:** a counter that discards late async results (tracker, session, thumbnails).

## Method note

The codebase is small: about 3k production lines in 24 files. I read the extracted 1787b22 tree directly and did not fan out to Explore agents. I made no repo writes outside this lane folder, no git writes, no builds and no app launch.
