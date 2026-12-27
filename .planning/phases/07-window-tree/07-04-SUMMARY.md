---
phase: 07-window-tree
plan: 04
subsystem: verification
tags: [ci, coverage, release-build, uat]
dependency_graph:
  requires: [07-03]
  provides: [07-HUMAN-UAT.md, phase-7 verification record]
key_files:
  created:
    - .planning/phases/07-window-tree/07-HUMAN-UAT.md
    - .planning/phases/07-window-tree/07-04-SUMMARY.md
metrics:
  tests: 224/224 green
  coverage: 71.17% (1585/2227 lines), minimum 60%
  analyze: succeeded; lint: 0 violations; Release build: succeeded (scratch derived data)
---

# 07-04 Summary: full check and real-session UAT

The `make ci` equivalent was run on a9740f4, with scratch derived data and result bundle so the founder's signed
Debug build in `AltTab/build` was not touched. All steps passed:

```
make lint                                              Done linting! Found 0 violations
make analyze test-coverage coverage-check \
  DERIVED_DATA=<scratch>/dd RESULT_BUNDLE=<scratch>/cov.xcresult LOG_DIR=<scratch>/logs
                                                       ** ANALYZE SUCCEEDED **
                                                       Executed 224 tests, with 0 failures
                                                       coverage: AltTab.app line coverage = 71.17% (1585/2227 lines), minimum 60%
cd AltTab && xcodebuild -project AltTab.xcodeproj -scheme AltTab -configuration Release \
  -derivedDataPath <scratch>/dd build                  ** BUILD SUCCEEDED ** (0 warnings)
```

`make build` (build.sh) was not used because it always writes to `AltTab/build`. The Release step above is the
same xcodebuild call, without the local signing arguments.

07-HUMAN-UAT.md lists 15 real-session checks. The seven the foreman asked for are: H1 other Space, H2 hidden app,
H3 fullscreen, H4 same-app order, H5 activation across Spaces, H6 unseen candidate, H7 empty-liveness safety.
Each row names the SPI fallback to use if it fails (07-CONTEXT §4).

No code changed in 07-04.
