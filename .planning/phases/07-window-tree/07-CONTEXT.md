# Phase 7: Window Tree — design (07-CONTEXT)

Status: implemented through 07-03. Amended by the foreman review (07-DESIGN-REVIEW.md, A1-A4) and by the founder's
decisions of 2026-12-21 (BRIEF-2, Q1-Q10; ARCH-DEEPEN C1-C5):

- Q1/C2: the store makes opening the switcher a synchronous memory read, so the switcher's load queue,
  committed-switch queue, replayed cycles and background executor are deleted; only the thumbnail session token stays.
- Q2/C1: store seam = `send(WindowEvent)` + reads; no update closure, no `reordered(_:)`.
- Q3: public API only (AX membership, CG `.optionAll` liveness, cached AX element); SPI only if founder UAT fails.
- Q4: CG-only candidates are listed.
- Q5/C3: one switch module (`WindowSwitcher`) reads `Placement`/`Membership`, does unhide/unminimize/raise/activate and
  returns a `SwitchOutcome`; the store records focus only on `.switched`. AX writes sit behind `WindowControlling`
  (system + recording adapters).
- Q6: no timers; `.alive` liveness on switcher open off the tap path; full scans on start/grant/Space change/wake/
  launch; an empty set or failed CG call never wipes the store.
- Q7/C4: `AppObservers` owns the per-app AX observer lifecycle; the tracker is an adapter.
- Q8/C5: thumbnails capture only `.onCurrentSpace`; others show their last thumbnail, else the app icon; the cache is
  folded into `WindowCapture`; the store reports dead windows (`onWindowsRemoved`).
- Q9: order = pure window recency across apps, minimized last. Q10: C6, C7 deferred.

Change note (2026-12-21): A1 the only app → window edge is `WindowNode.pid` (`AppNode.windowIDs` removed);
A2 `Membership` and `WindowState`/`Placement` enums replace `isMinimized`/`isOnScreen`/confirmed flags;
A3 `WindowEvent` + pure reducer `WindowTree.apply(_:)` replace the `update` closure; A4 no 30 s AX timer:
a CG-only liveness pass (`.alive`) on each switcher open, off the tap path. One refinement of A2: the stored
per-window state has three cases (`onCurrentSpace`, `minimized`, `elsewhere`); `appHidden` is derived from the
app node in `Placement`, so hide/unhide is O(1) and unhide does not forget that a window was minimized.
Date: 2026-12-21. Base: `evolve` at 1787b22.

## 1. Problem

macOS gives no usable "list of my windows in recency order". Today AltTab rebuilds a list on every
Option+Tab from `CGWindowListCopyWindowInfo(.optionOnScreenOnly)` plus AX minimized windows
(`WindowEnumerationService`), and keeps a separate MRU of window IDs (`MRUTracker`) that is pruned to
whatever that scan returned. Consequences (ARCH-REVIEW §5): windows on other Spaces, of hidden (Cmd-H)
apps and fullscreen windows are missing; every open scans the window server and every app over AX.

Phase 7 makes AltTab own its window model: one `WindowStore` with (1) the tree app → windows and
(2) the recency order of windows across all apps, maintained from events and groomed by reconciliation.

## 2. Model

All types are values in one struct `WindowTree` (pure, no system calls) changed only by the reducer
`apply(_ event: WindowEvent)`, and owned by the `WindowStore` class (lock + `WindowTree`). Tests are literal
event sequences against `WindowTree`. Source: `AltTab/AltTab/WindowTree.swift`, `WindowFacts.swift`.

```swift
enum Membership { case confirmed(AXUIElement), candidate }   // candidate = CG-only, never listed by AX
enum WindowState { case onCurrentSpace, minimized, elsewhere }  // stored per window
enum Placement { case onCurrentSpace, minimized, appHidden, elsewhere } // derived: app hidden wins

struct AppNode    { let pid; var name; var isHidden }          // no child list (A1)
struct WindowNode { let id: CGWindowID; let pid; var title; var membership; var state; var bounds }

struct WindowTree {
    private(set) var apps: [pid_t: AppNode]
    private(set) var windows: [CGWindowID: WindowNode]   // window.pid is the single app → window edge
    private(set) var recency: [CGWindowID]               // index 0 = most recently focused, all apps
    let excludedPID: pid_t                               // AltTab itself
    mutating func apply(_ event: WindowEvent) -> pid_t?  // returns an app to rescan (destroyed element)
    func children(of pid) -> [CGWindowID]                // derived from recency
    func placement(of id) -> Placement?
    func orderedWindows() -> [WindowInfo]
    func violations() -> [String]
}

enum WindowEvent {
    case appLaunched(AppFact), appTerminated(pid_t), appHidden(pid_t, Bool)
    case focused(AXWindowFact), windowCreated(AXWindowFact), windowChanged(AXWindowFact)
    case elementDestroyed(AXUIElement), scanned(SystemScan), alive(Set<CGWindowID>), switchConfirmed(CGWindowID)
}
```

Facts (what the system says, gathered on the worker, applied on main as events):

```swift
struct AppFact      { pid; name; isHidden }
struct AXWindowFact { id; pid; title; isMinimized; element }      // one window as AX lists it
struct CGWindowFact { id; pid; layer; bounds; isOnScreen; alpha; title } // one CGWindowList(.optionAll) row
struct AppScan      { app: AppFact; axWindows: [AXWindowFact]? }  // nil = AX failed (hung, not trusted)
struct SystemScan   { apps: [AppScan]; cgWindows: [CGWindowFact]; isFull: Bool }
```

Consumers see `WindowInfo` (value type): `placement: Placement` and `axElement` replace the stored
`isMinimized` (now computed from placement).

`WindowStoring` (07-02, replaced `WindowEnumerating` + `MRUTracking`, both deleted in 07-03):

```swift
protocol WindowStoring: AnyObject {
    func orderedWindows() -> [WindowInfo]                    // any thread, lock, no IPC: the hotkey path
    @discardableResult func send(_ event: WindowEvent) -> pid_t?
}
// WindowStore also offers onWindowsRemoved: (Set<CGWindowID>) -> Void, wired to the thumbnail module.
```

## 3. Identity

A window is its `CGWindowID`. It is unique for the window's lifetime, shared by CGWindowList, ScreenCaptureKit
and AX (through the `_AXUIElementGetWindow` SPI the app already uses), and stable across Space moves,
minimize, hide and fullscreen. It is not reused while the window lives; the window server allocates IDs
monotonically, so reuse after close is not a practical concern within a session.

The AX element is cached on the node because it keeps working when the window is on another Space
(AX lists only current-Space windows, see §4, but an element obtained earlier stays valid). A destroyed
window's element can still be compared with `CFEqual` (local, no IPC), which is how a destroyed
notification is mapped back to an ID without asking the dead window.

## 4. Sources of truth and platform limits

| Question | Source | Why |
|---|---|---|
| Which apps exist | `NSWorkspace.runningApplications` (regular only) + launch/terminate notifications | authoritative, local |
| Is window W alive | AX lists it, **or** `CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements])` contains its ID | CG `.optionAll` sees every Space, hidden apps, minimized and fullscreen windows; IDs only die when the window does |
| Is W a real, switchable window (membership) | seen in the app's AX `kAXWindowsAttribute` at least once (confirmed), or a CG-only candidate passing the filter below | AX lists only real windows of the app, but only on the **current Space** (plus minimized ones) |
| Title, minimized | AX when the app lists W now; else last known; CG `kCGWindowName` as fallback (needs Screen Recording) | |
| Bounds, on-screen | CG row | |
| Recency | events (focus/activation/switch); seed from CG z-order | macOS keeps no window recency |

Platform behaviour this relies on (from Apple docs, AX headers and the practice of other switchers;
not observed in this lane, which may not run the app; each one has a UAT row in 07-HUMAN-UAT.md):

1. `kAXWindowsAttribute` returns windows on the current Space and minimized windows; windows on other
   Spaces and fullscreen windows on their own Space are **not** returned. Windows of hidden apps are
   returned (believed; UAT H2).
2. `CGWindowListCopyWindowInfo` without `.optionOnScreenOnly` returns windows of every Space, hidden apps and
   minimized windows, plus non-window junk (offscreen helper windows, layer ≠ 0, tiny or transparent).
3. `kCGWindowIsOnscreen` is true only for windows visible on the current Space.
4. `NSRunningApplication.activate()` switches to a Space holding the app's front window when the user setting
   "When switching to an application, switch to a Space with open windows" is on (default on).
   Raising the target window with `AXRaise` + `kAXMain` first makes it the app's front window, so the Space
   switch goes to that window's Space.

CG-only candidate filter (a window AltTab has never seen in AX, e.g. on another Space since before launch):
layer 0, width and height ≥ 100, alpha > 0, owner is a known regular app, and **not** on screen while the app's
AX scan succeeded (an on-screen window AX does not list is a non-window surface). Junk that passes (an
offscreen layer-0 helper window larger than 100×100) would show as an extra entry with the app icon; UAT H6
measures it. Once AX lists the window (the user visits its Space), it becomes confirmed.

SPI (ADR 0002, adopted in 07-07 after founder UAT; all in `PrivateWindowAPI.swift`, resolved with `dlsym`,
public fallback when missing):

| SPI | Gives | Risk | Status |
|---|---|---|---|
| `_AXUIElementGetWindow` | AX element → CGWindowID | one symbol, stable since 10.x | in use since phase 1 |
| `_AXUIElementCreateWithRemoteToken` | AX elements of windows on other Spaces and fullscreen Spaces | element IDs are guessed (0..<1000, 0.1 s per app); may break per release | **in use (07-07)**: deep scans at start, grant, launch, Space change and wake, only for apps with unconfirmed window-like CG rows |
| `_SLPSSetFrontProcessWithOptions` + `SLPSPostEventRecordTo` | front one exact window by ID, across Spaces and into fullscreen | event-record bytes reverse engineered | **in use (07-07)**: first step of every switch |
| `CGSCopySpacesForWindows`, `CGSCopyManagedDisplaySpaces` | Space of each window | signatures changed across releases | not used (no Space label in the UI) |

Live check on the lane's machine (07-07): both SPIs resolve. A deep scan confirmed 9 other-Space windows that
the public scan could only list as candidates, and it took 0.32 s in total.

## 5. Events → store mutations

Workspace notifications are observed on main; AX callbacks arrive on the main run loop. Any AX IPC an event
needs runs on the tracker worker (`WindowTracker.axQueue`), and the result is applied on main through
`store.send(event)`, guarded by the tracking generation (06-05 F5).

| Event | Worker (IPC) | Store mutation (main) |
|---|---|---|
| start / Accessibility granted | full scan (§6) | `.scanned(scan)`; seeds recency from CG z-order for unknown windows |
| app launched (regular) | register AX observer; scan that app | `.appLaunched`, then `.scanned(scan)` for the app |
| app terminated | unregister observer | `.appTerminated(pid)`: removes the app and all its windows |
| app hidden / unhidden | — | `.appHidden(pid, Bool)`: windows stay, placement becomes `appHidden` |
| app activated | focused window → `AXWindowFact` | `.focused(fact)` (upsert + front) |
| AX focused window changed | resolve element → fact | `.focused(fact)` (counts within one app) |
| AX window created | resolve element → fact | `.windowCreated(fact)` (appended at the back; its focus event fronts it) |
| AX window miniaturized / deminiaturized | resolve element → fact | `.windowChanged(fact)` (state `minimized` / back) |
| AX title changed | resolve element → fact | `.windowChanged(fact)` (title) |
| AX element destroyed | — (no IPC: `CFEqual` against cached elements) | `.elementDestroyed(element)`; the returned pid is rescanned |
| active Space changed | full scan | `.scanned(scan)` (newly visible windows get confirmed and fresh attributes) |
| system woke | full scan | `.scanned(scan)` |
| switcher opened | CG IDs only (no AX), on the VM background executor | `.alive(ids)`: drops dead windows |
| switch confirmed (VM) | — | `.switchConfirmed(id)` |

AX notifications registered per app (on the application element): focused window changed, window created,
window miniaturized, window deminiaturized, title changed, element destroyed. Notifications that only
fire on the window element (destroyed, on some apps) are covered by reconciliation.

## 6. Reconciliation (grooming)

`WindowTree.apply(.scanned(scan))` is a pure function of (tree, scan). For each scanned app:

1. An AX-listed window whose ID resolves is upserted (confirmed). Membership and liveness proven by AX.
2. **Removal is evidence only (founder rule, 07-06).** A window leaves the store only when it is positively gone:
   its app terminated (`.appTerminated`), its AX element was destroyed (`.elementDestroyed`), or a successful,
   non-empty CG answer no longer has its ID (`.scanned` or `.alive`; a window AX lists in the same scan proves
   itself). Never because AX did not list it, never because CG says it is on screen, never because its app is
   missing from the running-apps list (such an app keeps its node while it still has windows). The candidate
   filter (§4) decides admission only. (History: 07-05 stopped removing confirmed windows on that rule after
   founder UAT H1; 07-06 removed the last two non-evidence removals: on-screen candidates, and windows of apps
   absent from a full scan.)
3. A CG-only window never seen is added as `.candidate` iff it passes the candidate filter (§4); when CG returns
   window names (Screen Recording granted), it also needs a title (07-05: drops untitled helper surfaces).
4. If the app's AX scan failed (`axWindows == nil`), its known windows are kept iff alive in CG, and
   candidates are admitted without the on-screen rule (AX cannot vote).

With `isFull`, an app absent from the scan loses its node only once it has no windows left. Its windows go
only when CG drops their IDs.
Windows new to the recency order are appended in CG z-order (front to back), so the first open after launch
shows the on-screen stacking order (replaces `MRUTracker.seedFromStackingOrder`).

When it runs and cost:

| Trigger | Scope | Cost (worker) |
|---|---|---|
| start, Accessibility granted, active Space changed, wake | full | 1 CG call + per regular app: 1 AX windows call + 3 attribute reads per window, all under the 0.5 s AX timeout |
| app launched, element destroyed, window created | that app | 1 CG call + one app |
| switcher opened (A4) | liveness only | one CG `.optionAll` call, no AX, off the tap path (VM background executor) |

What it fixes: missed or coalesced AX notifications (apps that do not post them, observers registered late),
windows closed without a destroyed notification, windows moved to another Space, ID-less states at launch.
No periodic AX polling (A4; phase 3 removed polling for CPU). A slow full timer comes back only if UAT shows
missed windows. The hotkey handler never scans: it reads the store under a lock.

## 7. Ordering rules

- One global recency list of window IDs; index 0 = most recently focused.
- Focus (app activation → its focused window, AX focused-window change, confirmed switch) moves the window to
  the front. Focus changes inside one app count: Cmd+` between two windows of one app reorders them.
- New windows enter at the back until they are focused (normally immediately, by their focus event).
- Removed windows leave the list; survivors keep their relative order (reconciliation never reorders).
- The tree's per-app order is derived from recency (`children(of:)`), so the two structures cannot disagree.
- Presentation (`orderedWindows()`): recency order, `minimized` placement after the others (phase 2 rule,
  kept). `appHidden` and `elsewhere` windows are ordered like visible ones.
- AltTab's own PID never enters the store.

## 8. Threading

- `WindowStore` guards `WindowTree` with an `NSLock`; every read and `send` is a short critical section with no
  IPC inside. The hotkey path (`SwitcherViewModel.activate` → `orderedWindows()`) is memory only.
- AX IPC (scans, focus resolution, observer register/unregister) stays on the serial tracker worker
  (`WindowTracker.axQueue`). CG calls run there too.
- Mutations from tracker results are applied on main and dropped if the tracking generation changed (06-05).
- The switcher reads the store synchronously on open (C2): no loading state, no committed-switch queue; a quick
  Option+Tab release confirms a list that already exists. Only the thumbnail session token remains.
- The CG liveness pass on open runs on a utility queue (not the serial AX worker), result applied on main.
- The switch (`WindowSwitcher`) runs on main, as activation did in phase 6, bounded by the 0.5 s AX timeout.

## 9. Activation across Spaces, hidden and minimized

`WindowSwitcher.switchTo(_:) -> SwitchOutcome` (07-03; replaced `WindowActivator`; SkyLight first since 07-07).
After unhide (`appHidden`) and unminimize (`minimized`, or hidden + minimized), it fronts the exact window by ID
through SkyLight (`WindowControlling.focusWindow`). This switches Space, fullscreen included, and works for
candidates that have no element. If the SkyLight sequence ran, it raises the element (when there is one) and
returns `.switched`. Only when SkyLight is unavailable does it take the public path below.

07-08 changes:
- As in alt-tab-macos, SkyLight result codes never gate the switch, and no app activation follows SkyLight.
  Activation fronted Chrome's normal window instead of its fullscreen one.
- The target ID is re-read from the element first, because a fullscreen transition re-creates the window under
  a new ID.
- Every switch is logged (Debug).

Switches on `placement`:
1. `appHidden`: `NSRunningApplication.unhide()` first.
2. Element: the cached `axElement` (confirmed membership; works across Spaces), else look the ID up in the app's
   AX windows (candidates).
3. `minimized`, or `appHidden` and AX says the element is minimized: set `kAXMinimized` false.
4. `kAXMain` true, then `AXRaise` on that element: it becomes the app's front window.
5. `app.activate()`: macOS switches to the Space of the app's front window (setting default on).
6. `AXRaise` again (an activation can re-front the app's previous key window on some apps).
No element at all (or raise refused): the app is activated alone and the outcome is `.appOnly`; the AX focus
notification then tells the store which window really got focus. The phase-1 title and first-window fallbacks
are gone: activating the app fronts its front window, which is what the first-window fallback approximated.
App gone, unminimize refused or activation refused: `.failed(reason)`, and the store records nothing.

### 9.1 Corrected switch (07-09; replaces the sequence above where they differ)

The order follows alt-tab-macos `Window.focus` and `applyFocus`, with the corrections from 07-CODEX-SWITCH-REVIEW.
Code: `WindowSwitcher`, with the system side in `SystemWindowControl`, on the serial `WindowSwitcher.queue`. A newer
switch supersedes a pending one.

1. **Preflight.** Check that the PID is live. A stale cached AX element is re-acquired by ID: AXWindows, then the
   focused or main window, then remote tokens. Read the hidden and minimized state live; never trust the cached
   placement. Re-read the current CGWindowID.
2. **Restore first.** Unhide, then set `kAXMinimized=false`. Wait for each to be observed, up to 1 s. Re-read the ID.
3. **Focus.** SkyLight: PSN, `_SLPSSetFrontProcessWithOptions(wid, 0x200)`, make-key records. Then AXRaise (no kAXMain
   write). If the raise fails, re-acquire the element and raise again.
4. **Verify.** Success means: the exact window is focused by its app, that app is front, the window is on screen, and
   its Space is visible (SkyLight Spaces, unknown allowed). Samples every 100 ms for up to 1.5 s.
   - If the window is covered: one re-raise.
   - If it never comes on screen: one more SkyLight round.
   - If it is on screen but not focused: no second synthetic click; the outcome is `appOnly`.
5. **No element** (Steam/CEF, or a candidate AX never listed): one exact SkyLight attempt with a short check (0.6 s).
   If that misses, reopen the app (`NSWorkspace.openApplication`, else `activate(.activateAllWindows)`), ask the
   tracker for a deep rescan of the app, and report `appOnly` unless the exact window is verified.
6. **Outcomes:** `switched`, `appOnly`, `unverified`, `superseded`, `failed(reason)`. Recency records only `switched`.
7. **Public path** (SkyLight unavailable): raise, activate, raise, then verify.

07-11 additions:
- **Cross-Space early round.** If the target was off screen and no Space move has started by 300 ms (window still
  off screen, visible Spaces unchanged), the next round goes at once instead of after 1.5 s. The last allowed round
  waits the full deadline.
- **Re-press joins.** A re-press for the window already in flight joins that request: its completion gets the same
  outcome, and it adds one round (at most 4 rounds in total). A request for another window still supersedes.
- **Upstream origin-Space repair.** For a known cross-Space target whose origin front app is a different app,
  `SLSSpaceSetFrontPSN(origin Space, origin front app)` runs after each round (`Window.swift` 592–597).
- **Panel timing.** The switcher panel is ordered out after the front request (`onFronted`), as upstream does.
- **Diagnostics.** Every round logs the active Space, each display's current Space and its Spaces, the display that
  holds the target's Space, the mouse location and the time since the last input. Misses log the same after the
  attempt.

### 9.2 Evidence, placement and switch hardening (07-12; Codex review 2, ARCH-DEEPEN N1)

- **Sequenced evidence.** Every fact carries a monotonic acquisition stamp (`EvidenceClock`): AX facts and app facts
  when read, CG samples before the call. Each window keeps the stamp of its newest positive evidence (`lastSeen`).
  Absence in a CG sample (`.scanned`, `.alive`) removes a window only if its `lastSeen` is older than the sample.
  Liveness uses the raw ID set: a row whose metadata does not parse still counts as alive.
- **No resurrection.** `.appTerminated` and `.elementDestroyed` leave tombstones with their event stamp. App facts,
  AX facts and CG candidates acquired before the tombstone are ignored. Each AX observer registration has its own
  token, so a cancelled registration never attaches, and a stale completion never clears a newer marker.
- **Placement from Spaces.** A `SpaceSnapshot` (visible Space of each display, plus window → Spaces from
  `CGSCopyWindowsWithOptionsAndTags` per Space) comes with every scan and every liveness pass, and on display
  topology changes. It sets the placement of all known windows. Minimized takes precedence. CG's on-screen bit is
  only the fallback for unknown membership.
- **Rekey (N1).** The same AX element under a new CGWindowID (a re-created window) rekeys the node: same recency
  position, no twin. A verified switch reports the landed ID and element (`SwitchReport`), and the store applies
  `.switchLanded(requested:landed:element:)`. A rekey is not a removal (ADR 0003).
- **Switch.**
  - Each round runs upstream's order with nothing in between: front, panel dismissal, make-key, raise, origin
    repair. Diagnostics are read after the round.
  - A retry re-observes and captures a fresh origin.
  - The ticket is checked at entry, after blocking reads, before every write and before publishing success, and
    the deferred reopen activation is gated on it.
  - Re-presses are consumed only where a round can follow, and the terminal decision is atomic with joins.
  - A covered window needs an uncovered sample before it counts as switched.

## 10. Invariants (each has an event-sequence test)

| # | Invariant |
|---|---|
| I1 | Windows and recency hold the same set; each ID once in recency; every window's pid is a tracked app (A1: one edge, so no separate tree-edge invariant) |
| I2 | `excludedPID` (AltTab) never appears |
| I3 | Placement is one enum; hide/unhide derive it without losing the stored window state |
| I4 | After `.focused(f)` or `.switchConfirmed(w)`, `recency[0] == w` (also for a window first seen in the event) |
| I5 | Focus within one app reorders that app's windows (w2 then w1 → w1, w2) |
| I6 | `.appTerminated(p)` removes every window of p; a later fact for p does not resurrect it |
| I7 | Reconcile keeps AX-listed windows and every known window CG still has (on or off screen); it drops only windows absent from both whose newest evidence is older than the sample (07-12). Property test: random scans without evidence never remove a window (07-06) |
| I8 | Reconcile is idempotent and preserves relative recency of surviving windows |
| I9 | Hide/unhide never drops windows |
| I10 | `.elementDestroyed` removes exactly its window and returns its pid for a rescan |
| I11 | Presentation: recency order, minimized after the others |
| I12 | Stale worker results (old generation) are not applied (07-02) |
| I13 | `.alive(ids)` drops every window not in ids and adds none |

`WindowTree.violations()` returns broken invariants I1–I2 as strings; tests assert it is empty after every step.

## 11. Plans (riskiest first)

| Plan | Content | Risk retired |
|---|---|---|
| 07-01 | Spike record (§4) + `WindowTree` (model, `WindowEvent` reducer, reconcile, invariants) + facts + `SystemWindowFacts`. Pure, unit-tested. **Done; holding for founder steering** | which facts to trust; reconcile correctness |
| 07-02 | `WindowStore` + `WindowStoring`; `WindowTracker` sends the §5 events, scans on worker; liveness on open; registrar registers the notification set | event coverage, threading |
| 07-03 | Synchronous switcher on the store (C2), `WindowSwitcher` with outcomes (C3), thumbnail module folded and placement-based (C5); delete `MRUTracker`, `WindowEnumerationService`, `WindowActivator`, `ThumbnailRepository`, `MRUTracking`, `WindowEnumerating`, `ThumbnailCaching` and their mocks/tests | no legacy path left; criteria 1, 4, 5 |
| 07-04 | `make ci`, coverage, 07-HUMAN-UAT.md, REPORT | |

Out of scope: Space labels in the UI, Q/W/M/H actions, distribution, settings for show-hidden/minimized.
