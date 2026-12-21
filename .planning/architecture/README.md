# AltTab architecture

C4 model of AltTab as it is built on branch `evolve`. The model lives in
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
| `C3-CompositionRoot` | 3 | `main.swift` and `AppDelegate`: what is constructed, in what order, and how the ViewModel is bound to the panel. |
| `C3-Input` | 3 | `HotkeyManager`: the CGEvent tap, the idle/active state machine, the delegate callbacks into `AppDelegate`. |
| `C3-Views` | 3 | `SwitcherPanel`, `ThumbnailView`, `PreferencesMenu`, `SettingsWindowController` and the system APIs they touch. |
| `C3-ViewModel` | 3 | `SwitcherViewModel` and the four collaborators it drives. |
| `C3-Services` | 3 | The service components, the protocol seam each one sits behind, and the macOS APIs they call. |

### "Container" means layer, not process

AltTab is a single menu bar process. The C2 "containers" are logical layers
(the Views, ViewModels, Services, Repositories split DOCS-03 asks for), not
deployable units. There is no network, no database and no second process.

### Reading the layers

```
main.swift -> AppDelegate (composition root, HotkeyDelegate, View <-> VM binding)
                 |- HotkeyManager (CGEvent tap)  --delegate--> AppDelegate --> SwitcherViewModel
                 |- SwitcherViewModel --> WindowEnumerating | ThumbnailCapturing | WindowActivator | MRUTracking
                 |- SwitcherPanel <-- onUpdate closure (set in AppDelegate)
                 |- WindowTracker (NSWorkspace + AXObserver) --> MRUTracker
                 `- PermissionManager, PreferencesMenu --> SettingsWindowController
```

Protocol seams (`AltTab/AltTab/Protocols.swift`): `AccessibilityProviding`,
`WindowEnumerating`, `ThumbnailCaching`, `ThumbnailCapturing`, `MRUTracking`,
`WindowTrackingService`. `HotkeyDelegate` is declared in `HotkeyManager.swift`.
`WindowActivator` has no protocol: `SwitcherViewModel` takes the concrete class.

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
| `AppDelegate` | `AppDelegate.swift` |
| `HotkeyManager` | `HotkeyManager.swift` |
| `SwitcherPanel` | `SwitcherPanel.swift` |
| `ThumbnailView` | `ThumbnailView.swift` |
| `PreferencesMenu` | `PreferencesMenu.swift` |
| `SettingsWindowController` | `SettingsWindow.swift` |
| `SwitcherViewModel` | `SwitcherViewModel.swift` |
| `AccessibilityService` | `AccessibilityService.swift` |
| `WindowEnumerationService` | `WindowEnumerationService.swift` |
| `MRUTracker` | `MRUTracker.swift` |
| `WindowTracker` | `WindowTracker.swift` |
| `WindowActivator` | `WindowActivator.swift` |
| `WindowCapture` | `WindowCapture.swift` |
| `PermissionManager` | `PermissionManager.swift` |
| `WindowInfo` | `WindowModel.swift` |
| `ThumbnailRepository` | `ThumbnailRepository.swift` |

## Known gaps the model does not hide

These come from `ARCH-REVIEW.md` section 4 and are open work, not diagram errors:

- **Click-to-switch is not wired (Q1).** `ThumbnailView.mouseDown` calls
  `SwitcherPanel.handleClick`, which highlights the cell and posts
  `.switcherClickedWindow`. Nothing observes that notification, and
  `SwitcherViewModel.selectWindow(at:)` has no production caller. The diagram
  therefore has no click arrow from the views to the ViewModel.
- **Thumbnails are captured once (Q2).** `WindowCapture` skips windows that are
  already in `ThumbnailRepository`, and nothing clears the cache in production.
- **Enumeration runs on the main thread (P1).** `WindowEnumerationService` makes
  AX calls on the hotkey path with no messaging timeout.
- **Stale capture can overwrite a newer session (Q3).** `SwitcherViewModel`
  checks `isActive` only; there is no session token.
- **Current Space only.** `.optionOnScreenOnly` hides windows on other Spaces
  and hidden apps.
- **Tracker is not re-armed after a late Accessibility grant (Q4).**
  `AppDelegate` calls `windowTracker.startTracking()` once at launch.
- **`PermissionManager.hasScreenRecordingPermission` is dead code**, and
  Settings uses a weaker probe (Q6).

Planned fixes are in `ARCH-REVIEW.md` section 6 (R1-R16).
