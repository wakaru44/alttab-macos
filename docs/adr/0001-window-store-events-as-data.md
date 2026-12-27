# 0001. Window store events as data

Status: accepted (2026-12-21)

## Context
Window state was mutated by update closures from several threads (tracker, AX observers, session). Hard to test and to reason about ordering.

## Decision
Every change is a `WindowEvent` value (`appLaunched`, `focused`, `windowCreated`, `scanned`, `alive`, `switchConfirmed`, ...). A pure reducer applies an event to the `WindowTree`. `WindowStore.send(_:)` is the only entry point; there is no update closure.

## Consequence
- The reducer is tested with plain values, no AX or CG.
- Callers cannot mutate the tree directly; new behaviour means a new event case.
- Ordering is the order events are sent on the store's queue.
