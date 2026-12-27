# Phase 3: Quality Assurance - Discussion Log

> **Audit trail only.** Do not use as input to planning, research, or execution agents.
> Decisions are captured in CONTEXT.md — this log preserves the alternatives considered.

**Date:** 2026-04-16
**Phase:** 03-quality-assurance
**Mode:** auto
**Areas discussed:** SwiftLint configuration, Window filtering fix, Permission polling elimination, Force unwrap policy

---

## SwiftLint Configuration

| Option | Description | Selected |
|--------|-------------|----------|
| Default rules + strict | SwiftLint defaults, enable force_cast/force_try/force_unwrapping | ✓ |
| Minimal rules | Only critical rules, permissive line lengths | |
| Strict + custom rules | Custom rules for project-specific patterns | |

**User's choice:** [auto] Default rules + strict (recommended default)
**Notes:** 120-char warning / 200-char error for line length. Pragmatic for AppKit code with long method signatures.

---

## Window Filtering Fix

| Option | Description | Selected |
|--------|-------------|----------|
| Relax incrementally with logging | Keep layer==0, relax onScreen, add debug logging | ✓ |
| Aggressive relaxation | Remove most filters, rely on MRU ordering | |
| Whitelist approach | Only show windows from known app types | |

**User's choice:** [auto] Relax incrementally with logging (recommended default)
**Notes:** Fix in WindowEnumerationService.swift. Include minimized windows but at lower MRU priority. Add debug logging for filtered-out windows.

---

## Permission Polling Elimination

| Option | Description | Selected |
|--------|-------------|----------|
| Remove timer, check on action | No polling, check only on user action, cache optimistically | ✓ |
| Reduce polling frequency | Keep timer at 30s+ interval | |
| Background notification | Listen for TCC change notifications | |

**User's choice:** [auto] Remove timer, check on action (recommended default)
**Notes:** Eliminates 60% CPU usage on WindowServer. Add manual Refresh button in Settings.

---

## Force Unwrap Policy

| Option | Description | Selected |
|--------|-------------|----------|
| Guard/if-let with documented exceptions | Replace all, allow IBOutlets and SPI bridge with comments | ✓ |
| Zero tolerance | No force unwraps anywhere, wrap SPI bridge too | |
| Pragmatic | Allow in non-public code, enforce only in public APIs | |

**User's choice:** [auto] Guard/if-let with documented exceptions (recommended default)
**Notes:** SwiftLint force_unwrapping rule enforces going forward. AppDelegate.swift has 13 occurrences — biggest cleanup target.

---

## Claude's Discretion

- Exact SwiftLint rule customizations beyond defaults
- Order of file-by-file lint fix pass
- Debug logging format for window filtering
- Static analyzer warning prioritization

## Deferred Ideas

- Dependabot/CodeQL → Phase 5
- Developer ID signing → Phase 5
- Full async/await migration → future
- Crash reporting → future
