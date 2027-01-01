# Deploying a build

AltTab is never deployed to a server or distributed. "Deploying" means building a commit and running it on your
own Mac. CI checks each push but builds nothing you run. This page is the summary; detail lives in:

- [README](../README.md#development): every `make` target.
- [dev-signing.md](dev-signing.md): the local signing identity that keeps permission grants across rebuilds.
- [.github/workflows/](../.github/workflows/): what CI runs.

## What CI does

| Workflow | When | What |
|---|---|---|
| `ci.yml` | every push to `main` or `evolve`, or run by hand | SwiftLint and fixture scrub (Linux), unit tests and the 75% coverage gate (macOS 26), gitleaks secret scan |
| `dev.yml` | by hand only | static analyzer, Release build, `make release-symbols` |

CI does not sign, build an app to download, tag, release or install anything. Pull requests do not trigger it.
A second push cancels the run in progress, and GitHub shows the cancelled run as failed: read the annotation.

macOS hosted runners are sometimes short: a job that waits 15 minutes fails with "not acquired by Runner" and tests
nothing (29 Dec 2026, four runs). Push again or re-run it; until it runs, the local checks below are the test gate.

## Deploy

You need a full Xcode 26 install and a clone. The day-to-day build is Debug, run from `AltTab/build`; a Release
install to `~/Applications` is the alternative.

1. **Check the commit.** If a Debug app from `AltTab/build` is running, pass a scratch `DERIVED_DATA` so the checks
   do not rebuild it under the running app.

   ```sh
   make lint fixture-check
   make analyze test-coverage coverage-check DERIVED_DATA=/tmp/alttab-dd RESULT_BUNDLE=/tmp/alttab-dd/cov.xcresult LOG_DIR=/tmp/alttab-dd/logs
   ```

   `make ci` runs everything including the Release build, but builds into `AltTab/build`.

2. **See what runs now**, in case you need to go back.

   ```sh
   pgrep -fl AltTab.app/Contents/MacOS/AltTab
   /usr/libexec/PlistBuddy -c 'Print AltTabGitCommit' AltTab/build/Build/Products/Debug/AltTab.app/Contents/Info.plist
   # e.g. 0f257af, or 0f257af+dirty; for a Release install: ~/Applications/AltTab.app/Contents/Info.plist
   ```

3. **Build.** Debug, from an exact commit (a `git archive` export has no `.git`, so pass the hash):

   ```sh
   repo=$PWD; sha=$(git rev-parse --short HEAD)     # from the repo root
   rm -rf /tmp/alttab-src && mkdir -p /tmp/alttab-src && git archive "$sha" | tar -x -C /tmp/alttab-src
   (cd /tmp/alttab-src && make build-debug DERIVED_DATA="$repo/AltTab/build" GIT_COMMIT="$sha")
   ```

   The app lands in the repo's `AltTab/build`, labelled with `$sha`. Or the Release install, which builds, stops the running instance and copies to `~/Applications`
   (`--system` for `/Applications`, needs sudo):

   ```sh
   ./build.sh install
   ```

4. **Switch over.**

   ```sh
   pkill -f AltTab.app/Contents/MacOS/AltTab
   open AltTab/build/Build/Products/Debug/AltTab.app      # or: open ~/Applications/AltTab.app
   ```

5. **Check.** Step 2 shows the new commit. The menu bar item shows both permissions granted. Option-Tab lists
   windows on other Spaces too. Debug builds log each switch to `~/Library/Logs/AltTab/events.log`
   (`switch report <id>: switched`).

## Roll back

Repeat step 3 with the earlier commit from step 2, then step 4. AltTab keeps no window data between runs (the store
is rebuilt at launch), so there is nothing to migrate. To remove it: `./build.sh uninstall`.

## If it fails

| What you see | What it means |
|---|---|
| `Error: Full Xcode required` | `xcode-select` points at the Command Line Tools. Select Xcode. |
| `errSecInternalComponent` on the first signed build | Keychain hiccup. Run the build again. |
| Hotkey does nothing, menu shows Accessibility missing | The grant went stale: the signature changed (ad hoc build). Create the signing identity ([dev-signing.md](dev-signing.md)) or run `make reset-perms` and grant again. |
| Old behaviour after a rebuild | A different copy is running, for example one in `~/Library/Developer/Xcode/DerivedData` that Spotlight found. Check step 2 and remove stray copies. |
| CI: "The job was not acquired by Runner" | GitHub never gave the job a runner. Nothing ran; the code was not tested. |

Checked with dry runs (`make -n build-debug`, `make -n install`) and by running `./build.sh build` at 4d2df29. Not
run while writing this page: `./build.sh install` and `uninstall` (they stop the running app).
