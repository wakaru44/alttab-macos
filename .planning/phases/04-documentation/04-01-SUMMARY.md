---
phase: 04-documentation
plan: 01
subsystem: documentation
tags: [structurizr, c4, readme, architecture, traceability]
dependency_graph:
  requires: [03-03]
  provides: [c4-workspace, as-built-codebase-docs, honest-readme, requirements-traceability]
  affects: [README.md, .planning/codebase, .planning/architecture, .planning/REQUIREMENTS.md]
key_files:
  created:
    - .planning/architecture/workspace.dsl
    - .planning/architecture/README.md
    - .planning/phases/04-documentation/04-01-PLAN.md
    - .planning/phases/04-documentation/04-02-PLAN.md
  modified:
    - README.md
    - .planning/codebase/ARCHITECTURE.md
    - .planning/codebase/STRUCTURE.md
    - .planning/codebase/TESTING.md
    - .planning/codebase/CONCERNS.md
    - .planning/REQUIREMENTS.md
decisions:
  - "C2 containers are logical layers inside one process, not deployables"
  - "The dead click path is documented in prose, not drawn as a relationship"
  - "Click-to-select is OPEN (ARCH-REVIEW Q1), overriding FACTCHECK section 3 which called it fixed"
  - "DOCS-05/06 (docstrings, rationale comments) deferred to 04-02, blocked until code lanes merge"
metrics:
  completed: "2026-12-21"
  tasks_completed: 5
  tasks_total: 5
---

# Phase 04 Plan 01: C4 workspace, as-built docs, README Summary

Structurizr C4 workspace with 7 views, four regenerated codebase docs, a README that no longer overclaims, and requirement traceability reconciled with phases 1-3 and Phase 5 work to date.

## Delivered

- **workspace.dsl** (DOCS-01..04): C1 system context (user plus 5 macOS services), C2 containers (6 logical layers), 5 C3 component views. 17 components, each a Swift type in `AltTab/AltTab/` (script-checked). Validates with `structurizr/cli validate`, exit 0.
- **`.planning/architecture/README.md`** (DOCS-07): views, "container means layer", validate/browse commands, component-to-file map, known gaps (dead click path, one-shot thumbnails, main-thread enumeration, stale capture, current Space only, tracker not re-armed, dead permission probe).
- **ARCHITECTURE, STRUCTURE, TESTING, CONCERNS** rewritten as built. CONCERNS: the original 15 re-statused (fixed 2, partial 2, in progress 1, open 7, monitor 3), wrong totals fixed, ARCH-REVIEW findings appended.
- **README.md** (DOCS-08): removed false claims (click-to-switch, "Capture Window Screenshots" menu item, 3-state machine, wrong source tree); added Limitations, permissions with TCC reset tip (`make reset-perms`), development commands including `make ci`, `coverage-check`, `analyze`, and the note that `make test`/`make build` now fail properly; architecture summary linking the DSL.
- **REQUIREMENTS.md**: ARCH/TRACK/TEST/QA Complete, QA-07 Deferred, BUILD-01..06 and ASSET-01/03/04/05 Complete, BUILD-07 mechanism done with gate failing (41.48 % < 60 %), ASSET-02 satisfied by alternative, DOCS-01..04/07/08 Complete, DOCS-05/06 Pending.

## Deviations

- Docker needed workarounds on this host: missing `docker-credential-desktop` (used an empty `DOCKER_CONFIG`) and the Docker Desktop socket at `~/.docker/run/docker.sock` (`DOCKER_HOST`). Documented in the architecture README.
- `structurizr/cli` prints a deprecation notice; it still validates. Image export to files produced nothing in this environment and was dropped (not required).
- Line numbers for `WindowEnumerationService.swift` are not cited in the docs because the test-fix lane is editing that file.
- TESTING.md counts are as of HEAD `8a06af0`; the test-fix lane will change them.

## Hand-off to 04-02

Blocked until code lanes merge. Task 0 of 04-02 re-baselines the DSL and docs against the merged code (new seams, removed dead code).
