# 07 design review (foreman, 2026-12-21) — against model-the-domain + foundational-thinking

Verdict: direction right (owned, normalized model + reducer-style updates + reconciliation; one recency list
with per-app order derived from it). Four amendments, to apply in 07-01 before the model hardens:

A1. One edge, not two. Drop `AppNode.windowIDs`; `WindowNode.pid` is the only app->window edge.
    Children of an app = derived (recency filtered by pid, or an index rebuilt inside the tree, never set
    by callers). Removes invariant I2 instead of testing it.

A2. Window state as a type, not booleans. Replace `isMinimized` + `isOnScreen` (+ app `isHidden` read per
    window) and the implicit "confirmed vs CG-only candidate" with explicit enums, e.g.
      enum Membership { case confirmed(AXUIElement), candidate }        // candidate = CG-only, never seen in AX
      enum Placement  { case onCurrentSpace, minimized, appHidden, elsewhere } // elsewhere = other Space/fullscreen
    Presentation and activation switch on these; no combination of flags can contradict.

A3. Events as data, store as reducer. Replace `update(_ body: (inout WindowTree) -> Void)` (open escape
    hatch) with `enum WindowEvent { appLaunched, appTerminated, appHidden(Bool), focused(fact),
    windowCreated(fact), windowChanged(fact), elementDestroyed, scanned(SystemScan), switchConfirmed(id) }`
    and `WindowTree.apply(_ event:)` (pure) / `WindowStore.send(_:)`. The §5 table becomes the switch;
    tests are literal event sequences.

A4. Groom without polling AX. Drop the 30 s full-AX timer (Phase 3 removed polling for CPU). Instead:
    one CG `.optionAll` liveness pass (no AX) on each switcher open, off the tap path, to drop dead IDs;
    full AX scan on start/grant/Space change/wake/app launch. Keep a slow full timer only if UAT shows
    missed windows.
