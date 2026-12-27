# Phase 7 review · 1787b22..4de9272

Static review and supplied live trace. Source paths below are relative to AltTab/AltTab unless qualified.
Upstream paths refer to the local copies under .planning/foreman/work/codex-switch/upstream/.

## Blocker

1. **The store can delete a living window using older evidence.** WindowTracker.swift:120–127,
   252–266, 293–308 and WindowTree.swift:229–231, 247–267. CG is sampled before the AX sweep
   (WindowFacts.swift:81–95), and the independent liveness queue can finish out of order. If a
   window is learned after a CG sample but before that sample applies, absence deletes it even
   though the sample predates the window. A partial scan can do this to another app's window.
   Also, WindowFacts.swift:140–145 discards a row with a valid ID if its owner/layer fails parsing.
   A single other parseable row then makes the reducer treat the dropped ID as dead.
   **Fix:** carry raw CG IDs separately from metadata and sequence observations at acquisition.
   Apply negative evidence only to IDs known before that sample and with no newer positive evidence.
   Test delayed liveness against a newer creation and a valid ID with missing metadata.

## Major

2. **Case 1 · Window focus changed, Space did not.** WindowSwitcher.swift:169–192 and
   PrivateWindowAPI.swift:117–125. At log line 8922, the first round gives Chrome front/AX
   focus on 6476 but Space 1459 stays hidden. Round two runs with the original Herdr/Space 11
   repair snapshot even though Chrome is now front. The 44600 request then supersedes it
   (8922–8923), leaving no completed second-round observation. The fresh 6476 request with
   Chrome front skips repair and lands in 448 ms (8925). The December 24 control already had
   6476 focused and lands in 519 ms despite origin repair (321). Success codes confirm submission.
   The observed failure is a missed cross-Space transition followed by supersession. The trace
   cannot isolate initial sibling restoration, origin repair, or a retry during an OS transition.

   **Upstream in this exact state:** Window.swift:393–409 snapshots origin and sibling state.
   Its sibling preselection is gated on a held left button (446–453), so it would skip that here.
   It submits the same front and make-key sequence (454–460, 558–564, SkyLight.framework.swift:133–137,
   WindowFocusEvent.swift:11–28), schedules panel dismissal immediately after the front call,
   and restores Herdr once (592–597). This build schedules dismissal after both event records,
   queries diagnostic IPC before AXRaise (WindowSwitcher.swift:173–181), then replays the
   synthetic click and old repair at 371 ms. Upstream's delayed coverage verification can
   re-raise the still-focused target (480–496, 519–536). Its other replay serves a newer intent
   after a superseded reorder (605–612). There is no evidence upstream lands this exact switch.
   **Fix:** match the first-attempt ordering and move diagnostics out of it. Reproduce the three
   starting states under the same topology with no follow-up press. Sample between front,
   make-key, raise and repair. Compare single-shot repair with repair deferred until the target
   Space is visible. If retrying, reobserve and capture a fresh origin, and allow time for landing.

3. **Case 2 · Placement is inferred from incomplete visibility.** WindowTree.swift:191–205,
   311–317 and WindowTracker.swift:177–181, 249–266. New and deminimized AX facts assume
   current Space, CG's on-screen bit can lag a transition, and only scanned apps get placement
   refreshed. At 8922 and 8925, 1459 is outside visible [6,11]. Cached placement affects thumbnails
   (WindowCapture.swift:54–56). The switch already observes live Space visibility.
   **Fix:** sample membership and current Space per display off-main, as upstream's visibility
   predicate does (Spaces.swift:59–85, Windows.swift:679–681). Apply the latest coherent snapshot
   across known windows, refresh on topology/Space changes and moves, and keep hidden/minimized
   precedence. Use CG visibility as fallback for unknown membership and keep it separate from
   liveness. Test 1459 hidden with a stale true CG bit and 11 visible on the second display.

4. **Superseded work still writes and can confirm stale focus.** WindowSwitcher.swift:113–155,
   209–237, 279–292. A queued obsolete request can unhide/unminimize or front an elementless
   target. A request superseded inside observe can still return switched and update MRU.
   An async reopen can also activate after a newer request. **Fix:** check the ticket at entry,
   after blocking reads, before each write and when publishing success. Gate deferred activation
   and test supersession during observe and both fallback paths.

5. **Joined requests can cut off verification without earning a round.** WindowSwitcher.swift:182–195,
   214–227, 236–237, 290–293. At the round cap a nudge ends polling immediately, then exits with
   the previous miss sample. On the public path it ends as unverified, and on the elementless
   path it triggers reopen early. **Fix:** consume nudges only where a round can actually be
   scheduled. Make join versus finish atomic at the terminal decision so a late press can retry.

6. **In-flight tracker results can resurrect terminated apps or destroyed windows.**
   WindowTracker.swift:185–207, 220–246, 293–303 and AppObservers.swift:133–137, 156–168.
   A queued activation result re-adds a PID after termination, and a pre-destroy scan can
   reinsert a closed ID. Pending registration can attach after quit. **Fix:** invalidate
   pre-event results by PID/ID and give each registration its own cancellation token. A stale
   registration completion must not clear the pending marker of a newer registration.

7. **A covered window is still reported as switched.** WindowSwitcher.swift:282–288.
   After one re-raise the next covered sample immediately returns landed even if the raise
   failed. **Fix:** require an uncovered sample within the existing deadline. Test a cover
   that persists after a refused raise.

## Minor

8. **Tests miss their named behavior.** AltTab/AltTabTests/Services/WindowSwitcherTests.swift:458–464
   has no assertion and passes with missing SPI or empty discovery. Use a known window fixture or
   explicitly skip unavailable SPI. AltTab/AltTabTests/Views/SwitcherPanelTests.swift:43–53 compares
   cells to the layout's own content size and skips even that when scrolling. Check actual clip
   bounds and scroll the last selected row into view on an overflowing grid.
