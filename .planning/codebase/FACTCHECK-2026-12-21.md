# factcheck REPORT

**Status:** done. STATE.md rewritten, ROADMAP.md progress fixed. No code, git state or out-of-scope files touched.

## Files touched
- `.planning/STATE.md` (rewritten)
- `.planning/ROADMAP.md` (3 phase checkboxes -> [x]; progress table rows 1-5)
- `.planning/foreman/work/factcheck/REPORT.md`

## Commands actually run
Read-only only: `git log`, `git show`, `git diff`, `git status`, `git branch -vv`, `git merge-base`, `git reflog`, `git stash list`, `git ls-files`, `grep`, `sed`, `cat`, `ls`, one `python3` string replace on ROADMAP.md. No build, no xcodebuild, no swiftlint, no `git add/commit`. Test counts below come from `grep -c 'func test'`, not from running tests.

## 1. Truth of project position (STATE.md contradictions)
- Phase dirs: `01-*` (4 PLAN+SUMMARY, 01-VERIFICATION status passed), `02-*` (4 PLAN+SUMMARY, 02-VERIFICATION passed 20/20, 2026-04-07), `03-*` (3 PLAN+SUMMARY, 03-VERIFICATION `status: human_needed` 6/6, 03-HUMAN-UAT.md `status: partial`, 3 tests `pending`). No `04-*` or `05-*` dir.
- git log: phase 3 execution `acae930` (2026-04-16 "complete phase execution"), `44f3521` (PROJECT.md evolved after phase 3). Then three non-GSD commits 2026-04-17/18.
- Truth: 3/5 phases complete, 11/11 plans, Phase 4 not started, Phase 3 UAT manual checks outstanding. Old STATE said `percent: 100` (frontmatter) vs `0%` (body), `Executing Phase 03` vs `Phase: 4`, `stopped_at: Phase 3 context gathered` (stale, true as of 2026-04-16 morning only; plans were created in `1c33ada` after). ROADMAP progress table also said phases 2/3 "0/n Planned" and phase 1-3 boxes unchecked: wrong.
- New STATE: percent 60, Phase 4 next, resume file = 03-HUMAN-UAT.md.

## 2. Untracked docs: accurate? commit?
- Why untracked: `.planning/config.json` has `commit_docs: false`; earlier SUMMARY files for phase 1 and 3 were committed manually (e.g. `625cc0b`), phase 2 ones were not.
- 02-0X-SUMMARY commit hashes (2d2d29d, 86f7967, d0fab85, b3c22e8, 2266497, 90c9896, 2273e9a, a715327) all exist (`git cat-file -t` = commit) and match the stated tasks.
- Claimed tests: 7 MRU + 7 EnumerationService + 20 ViewModel + 4 Thumbnail + 3 Activator + 5 tracking + 3 pipeline + 1 sanity = **50** in the target by grep (`AltTab/AltTabTests/**`). 02-VERIFICATION says 49, 02-03-SUMMARY says SwitcherViewModelTests has 19; tree has 20 (off by one, likely a test added after the summary, or miscount). Minor, not a false claim about existence.
- All 16 files named in 02-VERIFICATION exist and are in project.pbxproj (`TESTFILE*`, `MOCKFILE*`...), all 15 swift test files git-tracked.
- **Weak spot:** TEST-09 "60-80% coverage SATISFIED" is only backed by "coverage collected via -enableCodeCoverage"; no percentage was ever recorded. Actual coverage unknown. qa_report.md (other lane) also flags tautological assertions.
- Verdict: 02-01..04-SUMMARY and 02-VERIFICATION are accurate enough, **commit**. Add the caveat above if desired (outside my scope, `.planning/phases/**` not editable here).
- 03-CONTEXT.md (Status "Ready for planning", gathered 2026-04-16, decisions D-01..D-28): consistent with the executed plans (D-12/D-15 timer removed + Refresh button 753e377; D-28 serial queue 9656a57; D-24 deferral matches 03-VERIFICATION `deferred`). **Commit.** 03-DISCUSSION-LOG.md ("Audit trail only", Mode: auto): harmless, **commit**.
- **New defect found (not in any doc):** `AltTab/AltTabTests/WindowEnumerationServiceTests.swift` (added in `9656a57`, 3 tests) is NOT referenced in project.pbxproj (only `Services/WindowEnumerationServiceTests.swift` is, pbxproj lines 41/92/212/364). It never compiles or runs, and declares a second `WindowEnumerationServiceTests` class plus private duplicate mocks. 03-02-SUMMARY's "regression tests added" claim is therefore false in effect. Recommend: rename+add to the target or delete.

## 3. Blockers/Concerns status
| Item | Status | Evidence |
|---|---|---|
| STATE: TCC permission hell (ad-hoc signing) / CONCERNS #2 | OPEN | `CODE_SIGN_STYLE = Automatic`, no team/Developer ID (project.pbxproj:525,548,570,594); D-27 defers to Phase 5 |
| STATE: SCShareableContent polling / CONCERNS #3 | FIXED (needs UAT 1) | `753e377` removes `permissionStatusTimer` + deinit from SettingsWindow.swift, adds Refresh Status button (SettingsWindow.swift:107-108). Only `SCShareableContent.current` left: WindowCapture.swift:46 (capture path). Note PermissionManager.swift:40 still polls `AXIsProcessTrusted()` every 2s until Accessibility is granted: cheap, different API, not the concern |
| STATE: window filtering 68% / CONCERNS #4 | PARTIAL | `753e377`: PID-only self filter + NSLog on layer/bounds rejects (WindowEnumerationService.swift). `layer == 0`, `width>0,height>0`, `.optionOnScreenOnly` (WindowEnumerationService.swift:21) unchanged; visible-over-minimized MRU fix was `7190416` earlier. Rejection rate not shown reduced. UAT 3 pending |
| CONCERNS #1 zero tests | FIXED | Phase 2 commits 2d2d29d..a715327; 50 test funcs in tree. Coverage % unknown |
| CONCERNS #5 private SPI | OPEN, accepted | `_AXUIElementGetWindow` decl WindowModel.swift:23, used AccessibilityService.swift:26 (decision: keep) |
| CONCERNS #6 click-to-select | FIXED (stale concern) | ThumbnailView.swift:172 `mouseDown` -> `onClicked?()`, wired SwitcherPanel.swift:112; present since initial release `377a346` |
| CONCERNS #7 hotkey state machine | PARTIAL | serial queue `9656a57` HotkeyManager.swift:45,147,167,192,221; tap-disable recovery HotkeyManager.swift:163 and re-enable polling :130; no HotkeyManager tests (grep of AltTabTests = none) |
| CONCERNS #8 docs | OPEN | README exists (6.9K) but Phase 4 not started; no docstrings/structurizr checked |
| CONCERNS #9 hard-coded config | UNKNOWN/partly changed | Settings window + preferences menu exist (bb85442); hotkey/thumbnail size customisation not verified |
| CONCERNS #10 crash reporting | OPEN | no code found (not searched exhaustively) |
| CONCERNS #11, #12 security (monitor) | n/a | inherent |
| CONCERNS #13 thumbnail latency | UNKNOWN | thumbnails now behind setting on develop line (3693faa, ancestor of evolve); not runtime-verified |
| CONCERNS #14 macOS compat | n/a | monitor |
| CONCERNS #15 mixed concurrency | OPEN | low priority |
Also: CONCERNS.md summary says 10 issues / "Total Critical 3, Warnings 5, Debt 5" while the body lists 15; and #4/#5/#7 refer to `WindowModel.swift` which is now a 31-line file holding `WindowInfo` + SPI only. CONCERNS.md is stale for Phases 1-3 (it is under `.planning/codebase/**`, out of my scope).
Force-unwrap claim (03-VERIFICATION #4): grep finds one `as!` at AccessibilityService.swift:21 with swiftlint disable: matches.

## 4. Commits after phase 3 vs Phase 5 requirements
- `43bc633` (2026-04-17) Makefile: `test-coverage` target with `-resultBundlePath` + `xccov view`. Supports TEST-09 reporting; Phase 5 BUILD-07 (CI coverage gate) not covered.
- `5543e7e` (2026-04-18) pbxproj: removes 4 stale lines for a duplicate `BF2BA1C2/3` AppDelegate.swift reference (AppDelegate.swift still referenced 4x). Build hygiene, no requirement.
- `abd05f7` (2026-04-18) icon: `icon_base.svg` (512 viewBox), 7 PNGs 16..1024 in `AppIcon.appiconset`, Contents.json, `make icon` (rsvg-convert). Covers **ASSET-01** (512x512 base concept), **ASSET-03** (all sizes), **ASSET-04** (in Assets.xcassets), **ASSET-05** (menu bar SF symbol untouched; not diffed by this commit). **ASSET-02** ("via Gemini prompts") not literally: icon is a hand-written SVG; treat as satisfied-by-alternative or amend the requirement. Phase 5 success criterion 5 (icon visible in Finder/Applications) not verified. Note Contents.json is generated with `echo` lines in the Makefile: fragile.
- Not covered: BUILD-01..07 (no `.github/` dir; Debug has `-Onone`, Release config exists but not audited), CI, coverage gate.
- REQUIREMENTS.md traceability: all 41 rows still `Pending` and checkboxes unchecked, including Phase 1-3 (done). Out of my write scope; recommended update: ARCH/TRACK/TEST/QA -> Complete (QA-07 deferred to Phase 5), ASSET-01/03/04/05 -> Complete, ASSET-02 -> note.

## 5. Branches
- `git log evolve..X`: **main**: empty; **develop** (3693faa, merge-base = itself): empty; **migrate** (7190416, origin/migrate): empty; all three are ancestors of evolve. Only `feat/bring_back_screen-record` has a unique commit: `6506405 "trying to add pictures back"` (2026-04-06 01:18, off main 67ff770): PreferencesMenu.swift + WindowCapture.swift, adds `EnableScreenshotCapture` UserDefaults toggle + menu item. This is the same idea as develop's `d939fc8 feat: add setting to control screenshot taking` and `3693faa feat: non blocking screenshots`, both in evolve. It is a superseded early attempt.
- evolve = 55 commits ahead of main (`git log main..evolve`), tracks origin/evolve, in sync; remotes: origin (wakaru44/alttab-macos), upstream/originalrepo (sergio-farfan). `git stash list` empty, reflog shows only linear commits on evolve through `abd05f7`; no dangling branch work.
- "Half-way change lost": nothing in any branch/stash/reflog is unmerged except `6506405`. The lost half-way change is most likely **uncommitted working-tree edits** or session context. The tree currently shows only planning-file changes (no modified source). So no code was lost on disk beyond what the log shows.
- Recommendation: **evolve is canonical.** `feat/bring_back_screen-record` can be deleted (superseded). Note the "bring back screen-record" goal itself: on evolve, WindowCapture.swift:30 now calls `captureWithScreenCaptureKit` (thumbnails capture is live), so the feature the branch was reaching for is already in.

## 6. `_auto_chain_active`
- Diff: `.planning/config.json` flipped `false -> true` (uncommitted; `git diff`).
- Setters in `.claude/get-shit-done/workflows/`: `discuss-phase/modes/chain.md:41`, `discuss-phase-assumptions.md:647`, `plan-phase.md:1678`, `new-project.md:292` (set true when a run auto-chains discuss -> plan -> execute, e.g. `--auto`/`--chain`). Resetters: `execute-phase.md:155-159` ("clear ephemeral chain flag from any previous interrupted --auto chain... prevents stale true"), `transition.md:562,616`, `plan-phase.md:1667`, `chain.md:29`. Default `false` (`config-defaults.manifest.json:33`).
- Effect when true: auto-approves human-verify checkpoints and auto-selects decisions (`references/checkpoints.md:11`). 03-DISCUSSION-LOG says `Mode: auto`, so the 2026-04-16 discuss-phase run set it and the chain was interrupted (stopped_at "Phase 3 context gathered").
- **Recommend reset to `false`** now (stale; with `true`, a manual Phase 4 flow would silently auto-approve checkpoints). Not done by me: config.json is out of scope. Command: `$GSD_SDK query config-set workflow._auto_chain_active false`, or edit line 10. Do not commit the `true` value.

## 7. Verification of edits
Re-read STATE.md and ROADMAP.md. grep for `Executing Phase 03|Phase 3 context gathered|0%|percent` in STATE.md: only `percent: 60` and the intentional `stopped_at` line (now "Phase 3 complete (human UAT pending); Phase 4 not started"). Checkboxes: phases 1-3 `[x]`, 4-5 `[ ]`; progress table consistent with them.

## Recommend commit
- `.planning/STATE.md`, `.planning/ROADMAP.md`
- `.planning/phases/02-testing-infrastructure/02-0{1,2,3,4}-SUMMARY.md`, `02-VERIFICATION.md`
- `.planning/phases/03-quality-assurance/03-CONTEXT.md`, `03-DISCUSSION-LOG.md`
- `qa_report.md` only after qa-triage lane decides (belongs under `.planning/` rather than repo root)

## Recommend discard / do not commit
- `.planning/config.json` change (`_auto_chain_active: true`): `git checkout` it or set false
- `.codegraph/` (tool index; add to .gitignore), `.planning/foreman/` (lane scratch)
- Delete branch `feat/bring_back_screen-record` after Juan OKs (not touched by me)

## Deviations / open decisions
- Did not edit REQUIREMENTS.md, CONCERNS.md, config.json, 02/03 docs (out of scope); listed as recommendations.
- Percent computed by phases (60); GSD may recompute from plan counts (11/11 = 100%) on next update. Left `total_plans: 11` as before.

## Offered commit message
```
docs(planning): reconcile STATE and ROADMAP with phase 1-3 reality

Phases 1-3 complete (11/11 plans), Phase 4 next, Phase 3 UAT pending.
Record fact-check of blockers and concerns. Track phase 02 summaries
and phase 03 context.

Co-Authored-By: Claude Sonnet 5.5 <noreply@anthropic.com>
```
