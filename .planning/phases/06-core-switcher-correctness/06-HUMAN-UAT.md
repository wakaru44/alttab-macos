# Phase 6: Human UAT (real session)

Run on a signed or locally built app with Accessibility and Screen Recording granted, unless a check says otherwise.
None of these were run by the lane (launching the app was out of scope).

| # | Check | Steps | Expected | Covers |
|---|---|---|---|---|
| 1 | Click to switch | Hold Option, press Tab, click a thumbnail that is not selected, then release Option | The clicked window comes to front. Releasing Option does not switch again. | Criterion 1 |
| 2 | Quick switch | Tap Option+Tab and release at once, several times | Toggles between the two most recent windows. No panel flash needed. | 06-03 pending confirm |
| 3 | Reverse open | Option+Shift+Tab | Panel opens with the last window selected | Q10 |
| 4 | Cmd/Ctrl combos untouched | In an app that uses Cmd+Option+Tab or Ctrl+Option+Tab, press it | The app receives it; the switcher does not open | Q10 |
| 5 | Fresh thumbnails | Open the switcher, change a window's content (e.g. scroll a page), open again | Second open first shows the old image, then the new one within about a second | Criterion 3 |
| 6 | Closed window evicted | Close a window, open the switcher | The closed window is gone; no stale thumbnail for a reused window | Criterion 3 |
| 7 | Many windows | Open 15+ windows, open the switcher | Thumbnails fill in quickly (captures run 4 at a time); no crash | P3, Q9 |
| 8 | Hung app | Make an app unresponsive (e.g. `kill -STOP <pid>` on a test app), then Option+Tab | The switcher still opens within about a second; the hung app's minimized windows/titles may be missing. `kill -CONT <pid>` afterwards | Criterion 4 |
| 9 | Grant after launch | Remove AltTab from Accessibility, launch it, grant Accessibility when prompted, then switch windows inside one app with Cmd+` and open the switcher | The intra-app window you just focused is first in MRU (observers re-armed without a relaunch) | Criterion 6 (Q4) |
| 10 | App launched after AltTab | Launch a new app, switch between two of its windows with Cmd+`, open the switcher | The last-focused window of that app is ordered first | 06-04 activation retry |
| 11 | No Screen Recording | Revoke Screen Recording, open the switcher | App icons are shown, no crash, no repeated prompts | 06-02 regression |
| 12 | Tests do not disturb the desk | Run `make test` while working | No status item, Accessibility prompt or hotkey capture from the test host; only the switcher panel may flash (SwitcherPanelTests) | 06-05 hygiene |
| 13 | Two quick switches | With windows A (front), B, C: tap Option+Tab, release, and immediately tap Option+Tab, release again | You end on A again (A→B→A); neither switch is lost | 06-05 F1 |
| 14 | Quick switch then hold | Tap Option+Tab (release), then immediately Option+Tab and keep holding | The first switch happens, then the panel opens ordered with the just-activated window first | 06-05 F1 |
| 15 | Open/close spam | With 15+ windows, open and Esc the switcher 10 times quickly, then open and hold | Thumbnails of the last open arrive promptly; CPU settles (old captures cancelled) | 06-05 F3 |
| 16 | Several hung apps | `kill -STOP` two test apps, switch apps with Cmd+Tab a few times, then Option+Tab | Global keyboard stays responsive; switcher opens | 06-05 F5 |
