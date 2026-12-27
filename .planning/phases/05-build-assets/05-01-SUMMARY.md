---
phase: 05-build-assets
plan: 01
subsystem: build-ci
tags: [ci, github-actions, coverage, swiftlint, build-settings, icon]
requires: [03-03]
provides: [ci-workflow, coverage-gate, make-ci, hardened-runtime-adhoc, checked-in-icon-contents]
key_files:
  created:
    - .github/workflows/ci.yml
    - .github/scripts/coverage_check.py
    - .planning/phases/05-build-assets/05-01-PLAN.md
    - .planning/phases/05-build-assets/05-02-PLAN.md
  modified:
    - AltTab/AltTab.xcodeproj/project.pbxproj
    - Makefile
    - AltTab/AltTab/Assets.xcassets/AppIcon.appiconset/Contents.json
completed: "2026-12-21"
---

# Phase 05 Plan 01: Build configs, CI, coverage gate Summary

CI == local: `make ci` runs what GitHub Actions runs. Make targets no longer hide failures.

## Results (run natively, Xcode 26.2)
- `make lint`: 0 violations in 18 files.
- `make build` (Release): BUILD SUCCEEDED with `SWIFT_TREAT_WARNINGS_AS_ERRORS` and hardened runtime; `codesign -dvv` flags=adhoc,runtime.
- `make build-debug`: BUILD SUCCEEDED.
- `make analyze`: ANALYZE SUCCEEDED.
- `make test-coverage`: 60 tests, 0 failures (test-fix lane was editing tests concurrently; count may differ later).
- `make coverage-check`: **AltTab.app line coverage = 41.48% (711/1714)**. Below the 60% gate, so CI will be red until coverage rises.

## Requirement status
BUILD-01, 02: met (audit + Swift warnings-as-errors). BUILD-03, 04, 05, 06: ci.yml. BUILD-07: gate in place, currently failing (41.48%). ASSET-01/03/04/05: met by abd05f7, Contents.json now checked in. ASSET-02: alternative (SVG + rsvg-convert, not Gemini).

## Deviations
- `.github/scripts/` used for the coverage script (keeps it in the lane's scope).
- ci.yml untested on a real runner. macos-15 default Xcode is older than the local 26.2; if the project needs the newer one add `maruel/setup-xcode` or `xcode-select` step.
- Static analysis: the clang analyzer mostly checks C/ObjC; for pure Swift it adds little. Kept per BUILD-06.

## Manual check left
Icon visible in Finder/Applications (success criterion 5): launching the app was out of bounds for this lane. Asset catalog compiles; Release app has AppIcon.icns and Assets.car.
