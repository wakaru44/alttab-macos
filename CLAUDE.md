# AltTab (macOS) — agent notes

## Host toolchain exception (this project only)

This repo is exempt from the global "Docker first" rule (founder decision,
restated 2026-12-21). AltTab is a native macOS AppKit app; Docker cannot
build or test it.

- Xcode runs natively on the host: `make build`, `make build-debug`,
  `make test`, `make test-coverage`, `make lint` (`xcodebuild`, `xcrun`,
  `swiftlint`).
- Python runs on the host inside a project virtualenv: prefer `uv`
  (`uv venv`, `uv run`, `uv pip install`), else `python3 -m venv .venv`.
  Never install into the system or Homebrew Python.
- Still ask first: brew or other global installs, signing with real
  certificates, granting TCC permissions.

## Code navigation

The repo is indexed by CodeGraph (`.codegraph/`). Use
`codegraph explore "<symbols or question>"` before grep/Read.

## Planning

GSD lives in `.planning/` (STATE.md, ROADMAP.md, phases/). Foreman ledgers
live in `.planning/foreman/`.
