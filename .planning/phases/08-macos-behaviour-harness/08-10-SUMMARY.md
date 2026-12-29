---
phase: 08-macos-behaviour-harness
plan: 10
subsystem: release hygiene, diagnostics
key_files:
  modified:
    - AltTab/AltTab/{PrivateWindowAPI,AccessibilityService,WindowModel,WindowFacts,Protocols,AppDelegate,PreferencesMenu}.swift (M4)
    - AltTab/AltTab/{DebugEventLog,WindowDiagnostics}.swift (M8)
    - AltTab/AltTab/{WindowSwitcher,WindowSwitchTypes,WindowTracker,Observability}.swift (m1)
    - AltTab/AltTab/{TraceEncoder,TraceRecorder}.swift (m2)
    - AltTab/AltTab.xcodeproj/project.pbxproj (one Release setting)
    - Makefile (release-symbols only), scripts/fixture.py and scripts/corpus/README.md (paths)
metrics:
  tests: 368 XCTest (13 skipped) + 32 Swift Testing, 0 failures
  coverage: 80.01% (3970/4962), gate 75%
---

# 08-10 Summary: release hygiene (Codex review 3, M4, M8, m1, m2)

- **M4.** `WindowIDLookup` resolves the symbol at runtime. Without it AX gives no answer, so windows are listed from
  CGWindowList, and the menu starts with "Limited on this macOS version…", which explains what may not work.
- **M8.** The event log is now `~/Library/Logs/AltTab/events.log` and the store dump `~/Library/Logs/AltTab/store.json`:
  files 0600, folder 0700, links not followed. The log rotates once at 20 MB (`events.log.previous`).
- **m1.** The switcher's and tracker's log is nil in Release, and messages are evaluated only when there is a log. Six
  messages performed the action they described (raise, unhide, make-key); those actions now run first.
- **m2.** Each element token remembers the last line that mentions it. When the ring trims, older elements are released.
- **Release build settings.** `ENABLE_CODE_COVERAGE = NO` for the app target in Release: the binary no longer carries
  coverage counters or build-machine paths.
- **`make release-symbols`** also rejects the store dump, the event log and a direct link to the window-ID function.
- Tracker tests no longer write to the real event log.

**Limits.** The path without the window-ID function is tested by injection only; this macOS has the function.
