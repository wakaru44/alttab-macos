# Phase 7: Human UAT (real session)

Run on the signed Debug build of a9740f4 or later, with Accessibility and Screen Recording granted, unless a check
says otherwise. The lane ran none of these, because launching the app was out of scope. The unit tests cover the
model's rules. These checks cover what only macOS can show: what AX and CGWindowList really return, and what
activation really does across Spaces.

Setup: two desktops (Spaces) in Mission Control. Desktop 1 holds a Finder window and a TextEdit window "T1".
Desktop 2 holds a Safari window and a second TextEdit window "T2". Leave the macOS setting *System Settings →
Desktop & Dock → "When switching to an application, switch to a Space with open windows"* on (the default).

| # | Check | Steps | Expected | If it fails | Covers |
|---|---|---|---|---|---|
| H1 | Other Space listed | AltTab running; visit Desktop 2 once, return to Desktop 1, press Option+Tab | Safari and T2 are listed, with their last thumbnail or the app icon | Note whether they appear only after visiting Desktop 2: that is the AX limit (§4); see H6 for windows never visited | Criterion 3 |
| H2 | Hidden app listed | Focus TextEdit, press Cmd-H, press Option+Tab | T1 (and T2) are still listed | If missing, AX does not list hidden apps' windows and CG does not have them either: report it | Criterion 3 |
| H3 | Fullscreen window listed | Make Safari fullscreen (its own Space), go back to Desktop 1, press Option+Tab | The fullscreen Safari window is listed | — | Criterion 3 |
| H4 | Same-app window order | On one desktop with two TextEdit windows, focus T-A, then Cmd+\` to T-B, then Option+Tab and release | You land on T-A (the previously focused window of the same app), not on another app | If you land on another app, focus changes inside one app are missed: report it | Criterion 4 |
| H5 | Activation across Spaces | From Desktop 1, press Option+Tab, select T2 (on Desktop 2), release | macOS switches to Desktop 2 and T2 (not another TextEdit window) is frontmost | If the Space changes but the wrong window of TextEdit is in front, or the Space does not change: SPI fallback `_SLPSSetFrontProcessWithOptions` (07-CONTEXT §4); report which happened | Criterion 5 |
| H6 | Unseen candidate (window on another Space since before launch) | Quit AltTab. Open a new Preview window on Desktop 2. Return to Desktop 1, launch AltTab, press Option+Tab | The Preview window is listed (app icon, no title without Screen Recording) without visiting Desktop 2 first. Selecting it activates Preview (and its Space) | Count any extra entries that are not real windows (invisible helper windows). If there are any, write down the app names: SPI fallback `_AXUIElementCreateWithRemoteToken`, or tighten the candidate filter | Q4, §4 candidate filter |
| H7 | Empty-liveness safety | With windows on both desktops, put the Mac to sleep and wake it. Switch desktops quickly several times, then press Option+Tab repeatedly | The list never comes back empty or loses the windows of the other desktop | If windows vanish after wake or Space switch, report it: a failed CG answer should be ignored (Q6 guard) | Q6 |
| H8 | Minimized window | Minimize T1 (Cmd-M), press Option+Tab, select T1 | T1 is listed after the non-minimized windows; selecting it restores it and brings it to the front | — | Criteria 3, 5 |
| H9 | Hidden app activation | Cmd-H TextEdit, press Option+Tab, select T1 | TextEdit is unhidden and T1 is in front | — | Criterion 5 |
| H10 | Closed window disappears | Close T1, press Option+Tab | T1 is gone, and no stale thumbnail is shown | If T1 is still listed on the first open but gone on the second, the destroyed notification was missed and the liveness pass caught it: note it | Criterion 2 |
| H11 | Recency across apps | Focus Finder, then Safari, then T1, then press Option+Tab (hold) | The order is T1, Safari, Finder, … (per window, not per app) | — | Criterion 4, Q9 |
| H12 | Quick taps | Tap Option+Tab and release twice, quickly | A→B→A: you end on the window you started on | — | C2 regression |
| H13 | App launched after AltTab | Launch a new app, open two windows, switch between them with Cmd+\`, press Option+Tab | The last-focused window of that app is first after the current one | — | Criterion 2 |
| H14 | Thumbnails per placement | Open the switcher on Desktop 1 | Current-Space windows get fresh thumbnails. Windows on other Spaces or of hidden apps keep their last image, or show the app icon. Nothing flickers or captures blank images | — | Q8 |
| H16 | Store dump (Debug build) | After H1, read `/tmp/alttab-store.json` | Every real window on any Space has `"inStore": true`; rows with `"inStore": false` are helper surfaces, each with a `candidateRejection` reason | Send the file to the lane | 07-05 |
| H15 | Hung app | `kill -STOP <pid>` a test app, switch apps with Cmd+Tab a few times, press Option+Tab, then `kill -CONT <pid>` | The switcher opens at once (memory read). The hung app's windows may have stale titles | — | 06 regression |

Phase 6 rows still open (`06-HUMAN-UAT.md`) are partly superseded. Rows 2, 13 and 14 there (pending, quick and
committed switches) now go through a synchronous open (H12). Rows 1, 3–12, 15 and 16 still apply.

## 07-07 additions (SPI, grid panel)

Debug builds append every Space change, scan (per-app AX counts, deep or shallow), applied delta and rejection
reason to `/tmp/alttab-events.log` (07-07). Send that file with `/tmp/alttab-store.json` when a check fails.

| # | Check | Steps | Expected | Covers |
|---|---|---|---|---|
| H17 | Fullscreen switch | Make Safari fullscreen, go back to Desktop 1, Option+Tab, pick Safari | macOS moves into Safari's fullscreen Space with that window key | 07-07 SkyLight focus |
| H18 | Populated at launch | With windows on 2+ Spaces and a fullscreen app, quit and relaunch AltTab, press Option+Tab without visiting any Space | Every real window is in the grid, with titles (no app-icon-only entries for titled windows) | 07-07 remote-token discovery |
| H19 | Populated on first browse | Open a new window on Desktop 3 while on Desktop 1 (via Mission Control drag), switch to Desktop 3 and back, Option+Tab | The new window is listed | 07-07 deep Space-change scan |
| H20 | Whole list visible | With 20+ windows, Option+Tab | All windows are visible at once in a grid (cells shrink); a vertical scroller only appears past the minimum size | 07-07 grid (R10) |
| H21 | Grid keys | In the grid, Tab/Shift-Tab, left/right, up/down | Tab and arrows follow recency (row-major); up/down move one row; no wrap past the top or bottom row | 07-07 |
| H22 | Panel on the right screen | With two displays, move the mouse to the second, Option+Tab | The panel opens centred on the display with the mouse | 07-07 |

## 07-08 additions (fullscreen switching)

Every switch is now in `/tmp/alttab-events.log` (Debug build). Each entry has two lines:
- the target, its placement and membership, the steps run with the SkyLight result codes, and the outcome;
- 300 ms later, the frontmost app and its focused window.

| # | Check | Steps | Expected | Covers |
|---|---|---|---|---|
| H23 | Fullscreen Chrome | Chrome with one fullscreen window and one normal window; from Desktop 1 pick the fullscreen one | Chrome's fullscreen Space with that window, not the normal window; the "+300ms frontmost" line shows its ID | 07-08 |
| H24 | Fullscreen ↔ normal | Switch fullscreen → a normal window on Desktop 1 → back to fullscreen, three times | Each switch lands on the chosen window; no stale entry is left after toggling Chrome in and out of fullscreen (`/tmp/alttab-store.json` holds one ID per window) | 07-08 stale ID |
| H25 | Two fullscreen apps | Make Safari and Chrome fullscreen, then switch between them through AltTab | Each lands in its own fullscreen Space | 07-08 |

## 07-09 additions (verified switching)

Every switch writes one line to `/tmp/alttab-events.log` (Debug build). The line has timestamped steps: live hidden
and minimized state, the AX PID, the observation before, every write with its raw result, each verification sample
summary (front PID, focused and main window, on-screen, covered, window Spaces and visible Spaces), and the outcome.

| # | Check | Steps | Expected | Covers |
|---|---|---|---|---|
| H26 | Rapid cross-Space sequence | Chrome fullscreen → Herdr → Code (another Space) with AltTab, quickly, 5 times | Every switch lands on the chosen window and moves the display. A failed landing shows `missed` then `round 2` in the log, never a silent `switched` | 07-09 |
| H27 | Minimized Steam | Minimize Steam's main window, AltTab to Steam | Steam's window is restored and in front (reopen fallback); outcome `appOnly` or `switched`, never a Steam Helper surface left in front with `switched` | 07-09 |
| H28 | Hidden + minimized | Minimize a TextEdit window, Cmd-H TextEdit, AltTab to that window | Log shows unhide, then unminimize, then SkyLight; the window ends up in front | 07-09 |
| H29 | Stale element | Open a Chrome window, make it fullscreen and back twice, then AltTab to it | Log may show `cached element stale` / `acquire=true` or `id A->B`; the switch lands | 07-09 |

## 07-11 additions (cross-Space, same app)

| # | Check | Steps | Expected | Covers |
|---|---|---|---|---|
| H30 | Same app, two Spaces | Chrome window A on Desktop 1, window B on Desktop 2 (two displays as usual). From A, AltTab to B; from B to A; repeat 10 times, also starting from another app in front | Each switch lands on the first press. In the log, a `no Space move by 300ms` line is followed by a landed round 2 within about 1 s. Record any miss with its `input:` and `after:` lines | 07-11 |
| H31 | Rapid double press | AltTab to a window on another Space and press again for the same window within 1 s | The log shows `re-pressed while in flight: joins request N`; the switch lands; no `superseded` for that window | 07-11 |

