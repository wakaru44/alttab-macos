# AltTab

[![CI](https://img.shields.io/github/actions/workflow/status/wakaru44/alttab-macos/ci.yml?branch=evolve&style=flat-square&label=CI)](https://github.com/wakaru44/alttab-macos/actions/workflows/ci.yml)
![macOS 14+](https://img.shields.io/badge/macOS-14%2B-000000?style=flat-square&logo=apple&logoColor=white)
![Swift](https://img.shields.io/badge/swift-5.9%2B-F05138?style=flat-square&logo=swift&logoColor=white)
![Coverage](https://img.shields.io/badge/coverage-76%25-brightgreen?style=flat-square)
![MIT](https://img.shields.io/badge/license-MIT-blue?style=flat-square)

A window switcher for macOS. Cmd-Tab switches between apps. AltTab switches between windows, like Alt-Tab on Windows.

<!-- Screenshot goes here once Screenshots/switcher.png exists (blurred by .planning/foreman/work/presentation/blur.py). -->

This is a personal tool, forked from [sergio-farfan/alttab-macos](https://github.com/sergio-farfan/alttab-macos). It is not distributed: you build it from source and sign it with your own certificate.

## Use

Hold Option and press Tab. A panel shows a grid of windows, most recently used first. Keep Option down and cycle, then release Option to switch.

| Key | Action |
|-----|--------|
| <kbd>Option</kbd> + <kbd>Tab</kbd> | Open the switcher and highlight the next window |
| <kbd>Tab</kbd> / <kbd>Shift</kbd> + <kbd>Tab</kbd> | Next / previous (Option held) |
| <kbd>Option</kbd> + <kbd>Shift</kbd> + <kbd>Tab</kbd> | Open with the last window selected |
| <kbd>←</kbd> <kbd>→</kbd> | Previous / next |
| Click a window | Switch to it at once |
| Release <kbd>Option</kbd> or press <kbd>Return</kbd> | Switch to the highlighted window |
| <kbd>Escape</kbd> | Cancel |

The list covers every window, not only the ones on the current Space: windows on other Spaces, fullscreen windows, minimized windows and windows of hidden apps. Switching restores a minimized window, changes Space if needed and verifies that the window really came to the front.

Thumbnails are live only for windows on the current Space. The others show their app icon. Titles come from the Accessibility API.

There are no preferences. The hotkey and appearance are fixed. The menu bar item shows permission status and a Launch at Login switch.

## Build and install

You need macOS 14 or later and a full Xcode install (not only the command line tools).

```bash
git clone https://github.com/wakaru44/alttab-macos.git
cd alttab-macos
./build.sh install          # builds Release, installs to ~/Applications
open ~/Applications/AltTab.app
```

`./build.sh install --system` installs to `/Applications` and needs sudo. `./build.sh uninstall` removes it.

### Permissions

| Permission | Needed | Why |
|-----------|--------|-----|
| Accessibility | Yes | Global hotkey, window titles, raising and focusing windows |
| Screen Recording | Optional | Thumbnails. Without it the switcher shows app icons |

Grant them in System Settings > Privacy & Security. macOS drops these grants when the app's signature changes, and an ad hoc signature changes on every build. To keep them across rebuilds, create a self-signed certificate named `AltTab Local Dev` once. `make build` and `make build-debug` use it when it exists. Details and the check commands are in [docs/dev-signing.md](docs/dev-signing.md). If a grant still goes stale, `make reset-perms` clears it.

## How it works

A CGEvent tap catches Option+Tab, and a small pure state machine decides what each key does. The switcher is a non-activating panel, so it never steals focus from the app you are in.

AltTab keeps its own model of your windows instead of asking the system every time. Events such as app launches, window creation and focus changes go through a pure reducer into a window store (apps with their windows, plus one global recency order). Periodic scans of Accessibility and CGWindowList reconcile the store. A scan never removes a window it has not seen die, because Accessibility only lists the current Space.

Windows on other Spaces and fullscreen windows need private APIs. They follow the approach of [alt-tab-macos](#credits).

Read more:

- [CONTEXT.md](CONTEXT.md): the terms used in the code.
- [docs/adr/](docs/adr/README.md): the four architecture decisions.
- [.planning/architecture/workspace.dsl](.planning/architecture/workspace.dsl): C4 diagrams in Structurizr DSL. See its [README](.planning/architecture/README.md).

## Development

Xcode runs natively on the host. There is no Docker build for an AppKit app.

| Command | What it does |
|---------|--------------|
| `make build` / `make build-debug` | Release / Debug build |
| `make run-debug` | Debug build, relaunch, logs in `/tmp/alttab-debug.log` (`make logs` tails it) |
| `make test` | Unit and integration tests (about 300) |
| `make coverage-check` | Line coverage of the app target (about 76%, fails below 60%) |
| `make lint` | SwiftLint, strict |
| `make analyze` | Xcode static analyzer |
| `make ci` | Lint, analyze, tests with coverage, coverage check, build. The same steps as GitHub Actions |
| `make reset-perms` | Reset the Accessibility and Screen Recording grants |
| `make help` | All targets |

Each xcodebuild run logs to `AltTab/build/xcodebuild-<target>.log`.

## Credits

The techniques for listing and switching to windows on other Spaces and fullscreen windows (finding
windows via `_AXUIElementCreateWithRemoteToken`, focusing an exact window with
`_SLPSSetFrontProcessWithOptions` plus the make-key-window event records, restoring before focusing, and
verifying the result) follow [alt-tab-macos](https://github.com/lwouis/alt-tab-macos) by Louis Pontoise and
contributors (GPL-3.0). AltTab's code is an independent implementation; credit for the approach goes to
that project.

The base app is [sergio-farfan/alttab-macos](https://github.com/sergio-farfan/alttab-macos) by Sergio Farfan.

## License

[MIT](LICENSE), Sergio Farfan.
