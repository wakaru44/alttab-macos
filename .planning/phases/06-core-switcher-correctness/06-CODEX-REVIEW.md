# Codex review — evolve, abd05f7..1467df8

Static review of the requested commit range. Findings refer to the end commit.
No build, tests or app launch performed. No blocker found; major findings follow.

## Major

1. **A confirmed switch is silently discarded by the next hotkey session.**
   AltTab/AltTab/SwitcherViewModel.swift:58–76,117–126.
   Press and release Option+Tab, then immediately press and release again while
   enumeration A is still running. A records pendingConfirm, but B clears it
   and increments sessionID. A's result is discarded, so only B switches.
   Even if B completes first, this violates the two completed user actions.
   Fix: distinguish an unconfirmed/cancelled load from a committed selection.
   Serialize committed switches and collect/order the next session after the
   first activation, or otherwise preserve ordered committed input. Test two
   releases before either collection completes, in both completion orders.

2. **Old capture tasks can undo cache eviction and overwrite newer thumbnails.**
   AltTab/AltTab/WindowCapture.swift:24–48;
   AltTab/AltTab/ThumbnailRepository.swift:16–36.
   Open A and start capturing window X. Close X, open B, and evict X. A's
   detached task subsequently stores X again. For a surviving window Y,
   capture A can also overwrite the newer B image if A finishes last.
   The ViewModel session guard protects the displayed list but never the cache.
   A later open can display the stale image (including an unrelated image if
   the window ID has been recycled).
   Fix: assign a capture generation at request time, commit results only if
   still current, and perform generation validation plus cache writes atomically.
   Test overlapping captures with deliberately reversed completion order and
   eviction between requests.

3. **Repeated switcher opens create unbounded concurrent capture work.**
   AltTab/AltTab/WindowCapture.swift:42–48;
   AltTab/AltTab/WindowSnapshotter.swift:16–28,72–90.
   The four-task limit applies to a single snapshots call. With many windows,
   quickly open and cancel the panel repeatedly while screenshot calls are
   slow. Each open creates another detached task and another independent
   four-wide group, all continuing after cancellation, competing with the
   current session. Stale sessions can delay the current thumbnails and consume
   substantial memory and ScreenCaptureKit resources.
   Fix: retain/cancel capture tasks when sessions end or are superseded, stop
   scheduling children when cancelled, and enforce a shared concurrency limit
   across any outstanding operations. Test multiple overlapping requests.

4. **Accessibility grant can be missed between two trust checks.**
   AltTab/AltTab/AppDelegate.swift:89–103;
   AltTab/AltTab/PermissionManager.swift:24–29,39–45.
   If trust becomes available after AppDelegate's false AXIsProcessTrusted
   result but before ensureAccessibility performs its own check, the latter
   returns without starting a timer or posting a grant. AppDelegate then
   subscribes forever. The tap never starts and existing AX registrations
   are never rearmed. This is inherited startup logic with a newly affected
   tracker rearm path.
   Fix: install the observer before checking/prompting, and make the permission
   manager report already-granted state as well. Make the resulting startup
   handler idempotent and remove the observer token after grant.

5. **The main run loop can still stall for multiple AX timeouts.**
   AltTab/AltTab/WindowTracker.swift:104–113,122–134,155–165;
   AltTab/AltTab/AppDelegate.swift:64,109–111;
   AltTab/AltTab/HotkeyManager.swift:115.
   With several hung regular apps, the new grant handler starts the event
   tap then synchronously registers observers for every app on main.
   Activation notifications also synchronously register and query focused
   windows on main. The timeout in AccessibilityService is per AX message,
   not per registration batch. The tap shares that run loop, so accumulated
   delays can interrupt global keyboard handling. The startup path also
   registers before the timeout is guaranteed to have been applied after grant.
   Fix: apply the AX timeout before rearming, move registration IPC and focus
   queries onto a controlled worker, and serialize lifecycle changes/results
   on the main thread with PID/generation checks. Keep run-loop source
   attachment/removal and MRU mutations main-owned.

## Minor

6. **Async thumbnail completion contract leaves state mutations on caller thread.**
   AltTab/AltTab/SwitcherViewModel.swift:92–96;
   AltTab/AltTab/Protocols.swift:52–54.
   The current WindowCapture implementation delivers on main, but the protocol
   has no such requirement. A background-delivering conformer races cancel,
   selection and new activation because only onUpdate is dispatched to main.
   Fix: dispatch the entire guard and mutation onto main, or explicitly
   enforce main isolation for the protocol and all implementations. Add a
   worker-queue completion test. This is a latent contract defect, not a
   demonstrated race in the default production wiring.

7. **Deinit test cannot detect retained workspace observer tokens.**
   AltTab/AltTabTests/Integration/WindowTrackerLifecycleTests.swift:83–89.
   Removing the explicit removeObserver calls from deinit would still leave
   the weak-self closures inert after tracker release, and the test would
   pass. It checks callbacks, not token removal. Fix: inject a registration
   facade that records removal of each token and use a weak tracker reference
   plus explicit removal assertions. The stopTracking test does exercise
   observer removal while the tracker is still alive.

8. **Parallel local CI races its own prerequisites and overwrites logs.**
   Makefile:13,49,56–58,66–67,73.
   Running make -j ci (including MAKEFLAGS inherited from the environment)
   allows coverage-check to run before test-coverage creates its bundle;
   analyze and tests write the same xcodebuild.log and use shared derived
   data concurrently. Even sequential GitHub CI overwrites the test log with
   later commands that use XC_LOG if those commands are run after tests.
   Fix: express the required order through a sequential recipe or explicit
   dependencies, and use distinct logs per operation. The GitHub workflow
   itself executes its listed steps sequentially.

## Scope notes

- The default thumbnail delivery and window-list delivery are on main.
  Cache key mutations are individually locked; the major cache issue is
  request ordering, rather than a missing mutex.
- WindowTracker's workspace closures capture self weakly and stopTracking
  removes their tokens and AX run-loop sources. No new strong retain cycle
  found in the default controller wiring.
- The permission notification observer in AppDelegate.swift:97–102 discards
  its token. It is an inherited process-lifetime registration; removing it
  after grant also addresses finding 4.
- The state-machine, stale ViewModel completion and bounded-map tests contain
  meaningful assertions. The bounded-map test covers only one invocation,
  and stale ViewModel completion tests do not exercise the cache side effect.
- No new definite ScreenCaptureKit API misuse or CI coverage-gate bypass
  identified from static inspection.
