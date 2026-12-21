# AltTab architecture

C4 model of AltTab as it is built on branch `evolve` after Phase 6 and its review fixes (`6951391`). The model lives in
[`workspace.dsl`](workspace.dsl) (Structurizr DSL). This page says what each
view shows, how to render and validate it, and where the model is deliberately
blunt about what does not work yet.

Sources: `.planning/codebase/ARCH-REVIEW.md` sections 2-3 (as-built review),
checked again against `AltTab/AltTab/*.swift`. Requirements: DOCS-01..04, DOCS-07.

## Views

| View key | C4 level | Shows |
|----------|----------|-------|
| `C1-SystemContext` | 1 | AltTab, the user, and the five macOS services it depends on (Accessibility, WindowServer, ScreenCaptureKit, AppKit/NSWorkspace, ServiceManagement). |
| `C2-Containers` | 2 | The six logical layers inside the one AltTab process: Composition Root, Input, Views, ViewModel, Services, Repository. |
| `C3-CompositionRoot` | 3 | `main.swift` and `AppDelegate`: what is constructed and wired, including `SwitcherController`. |
| `C3-Input` | 3 | `HotkeyManager` (CGEvent tap), the pure `HotkeyStateMachine`, and the delegate calls into `SwitcherController`. |
| `C3-Views` | 3 | `SwitcherPanel`, `ThumbnailView`, `PreferencesMenu`, `SettingsWindowController` and the system APIs they touch. |
| `C3-ViewModel` | 3 | `SwitcherViewModel`, `SwitcherController` and the services and views around them. |
| `C3-Services` | 3 | The service components, the protocol seam each one sits behind, and the macOS APIs they call. |

### "Container" means layer, not process

AltTab is a single menu bar process. The C2 "containers" are logical layers
(the Views, ViewModels, Services, Repositories split DOCS-03 asks for), not
deployable units. There is no network, no database and no second process.

### Reading the layers

```
main.swift -> (AppEnvironment: no AppDelegate under XCTest) AppDelegate (composition root)
                 |- AccessibilityGate -> PermissionManager (AccessibilityRequesting) ; onAvailable -> hotkey start + tracker re-arm
                 |- HotkeyManager (CGEvent tap) -> HotkeyStateMachine (pure) ; delegate = SwitcherController
                 |- SwitcherController (HotkeyDelegate; binds SwitcherViewing <-> SwitcherViewModel)
                 |     |- SwitcherPanel (click -> onSelect) ; endSession() -> HotkeyManager
                 |     `- SwitcherViewModel --> WindowEnumerating | ThumbnailCapturing | WindowActivator | MRUTracking
                 |- WindowCapture --> ThumbnailCaching (ThumbnailRepository, generations), WindowSnapshotting (ScreenCaptureSnapshotter -> AsyncLimiter)
                 |- WindowTracker (NSWorkspace + AXObserverRegistering, AX IPC on a worker queue) --> MRUTracker
                 `- PermissionManager, PreferencesMenu --> SettingsWindowController
```

Protocol seams (`AltTab/AltTab/Protocols.swift`): `AccessibilityProviding`,
`WindowEnumerating`, `ThumbnailCaching`, `ThumbnailCapturing`,
`WindowSnapshotting`, `MRUTracking`, `WindowTrackingService`. Also
`HotkeyDelegate` (`HotkeyManager.swift`), `SwitcherViewing`
(`SwitcherController.swift`), `AXObserverRegistering` (`WindowTracker.swift`) and
`AccessibilityRequesting` (`PermissionManager.swift`).
`WindowActivator` still has no protocol: `SwitcherViewModel` takes the concrete
class (ARCH-REVIEW A1, open).

## Render and validate

The Structurizr CLI runs in Docker, so nothing is installed on the host:

```bash
# Validate (exit code 0 and no error text means the workspace is valid)
docker run --rm -v "$PWD/.planning/architecture":/usr/local/structurizr \
  structurizr/cli validate -workspace workspace.dsl
```

To browse the diagrams interactively, run Structurizr Lite on this folder and
open <http://localhost:8080> (documented upstream usage; not run in this lane,
only `validate` was):

```bash
docker run --rm -p 8080:8080 -v "$PWD/.planning/architecture":/usr/local/structurizr \
  structurizr/lite
```

Notes:

- `structurizr/cli` is no longer updated upstream (it prints a notice). It
  still validates this workspace. If it is removed from the registry, use the
  `structurizr/structurizr` image and its `validate` command instead.
- On Docker Desktop with a missing credential helper, point `DOCKER_CONFIG` at
  a folder holding `{}` as `config.json` for the pull, and set `DOCKER_HOST` to
  the Docker Desktop socket if the default socket is absent.

## Keeping it true

Every component in the DSL is a Swift type in `AltTab/AltTab/`. When a type is
added, renamed or rewired, update `workspace.dsl` in the same change and re-run
the validation above. Component-to-type map:

| Component | Swift file |
|-----------|------------|
| `main.swift` | `main.swift` |
| `AppEnvironment` | `AppEnvironment.swift` |
| `AccessibilityGate` | `AccessibilityGate.swift` |
| `AppDelegate` | `AppDelegate.swift` |
| `HotkeyManager` | `HotkeyManager.swift` |
| `HotkeyStateMachine` | `HotkeyStateMachine.swift` |
| `SwitcherPanel` | `SwitcherPanel.swift` |
| `ThumbnailView` | `ThumbnailView.swift` |
| `PreferencesMenu` | `PreferencesMenu.swift` |
| `SettingsWindowController` | `SettingsWindow.swift` |
| `SwitcherViewModel` | `SwitcherViewModel.swift` |
| `SwitcherController` | `SwitcherController.swift` |
| `AccessibilityService` | `AccessibilityService.swift` |
| `WindowEnumerationService` | `WindowEnumerationService.swift` |
| `MRUTracker` | `MRUTracker.swift` |
| `WindowTracker` | `WindowTracker.swift` |
| `WindowActivator` | `WindowActivator.swift` |
| `WindowCapture` | `WindowCapture.swift` |
| `ScreenCaptureSnapshotter` | `WindowSnapshotter.swift` (type is `ScreenCaptureSnapshotter`) |
| `AsyncLimiter` | `WindowSnapshotter.swift` (actor) |
| `PermissionManager` | `PermissionManager.swift` |
| `WindowInfo` | `WindowModel.swift` |
| `ThumbnailRepository` | `ThumbnailRepository.swift` |

## Known gaps the model does not hide

Phase 6 resolved ARCH-REVIEW Q1-Q5, Q9, Q10, P1, P3, A2 and A3 (see the
"Status after Phase 6" section of `.planning/codebase/ARCH-REVIEW.md`). Still
open, and visible in the model:

- **`SwitcherViewModel` depends on the concrete `WindowActivator` (A1).** The
  C3-ViewModel view shows no protocol on that edge.
- **The panel rebuilds every cell on each update (P2).** Selection-only updates
  and a grid layout are R10.
- **Current Space only.** `.optionOnScreenOnly` hides windows on other Spaces,
  fullscreen apps and hidden apps (R8).
- **Services call system APIs directly (A4)**: CGWindowList in
  `WindowEnumerationService` and `MRUTracker`, `NSRunningApplication` in
  `WindowActivator`. `AccessibilityService`, the tracker's observer
  registration and the snapshotter are behind seams.
- **Two permission code paths (A5)** and a dead `PermissionManager.hasScreenRecordingPermission`; the Settings Screen Recording probe is weak (Q6, Q7).
- **No preferences** (R11); signing is ad hoc (R5).

Planned fixes: `ARCH-REVIEW.md` section 6 (R1-R16).
