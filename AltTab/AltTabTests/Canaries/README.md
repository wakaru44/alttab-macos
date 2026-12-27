# macOS canaries (08-04)

Live checks of what AltTab believes about macOS (A1-A12, `.planning/phases/08-macos-behaviour-harness/08-CONTEXT.md` §4). They use only the test host's own windows and skip themselves in every normal run.

## Run

```
make canary                  # non-disruptive set: own windows only, nothing takes focus or changes your Space
make canary DISRUPTIVE=1     # also A4 fullscreen, A6 front process, A8 Space switch (Control-Right/Left), A11 key window
make canary CANARY_EXPECTATIONS=<file>   # check against another expectation file (a wrong file proves the message)
```

Run before a release, after a macOS update, and after a change to a seam (tracker, facts, switch, Spaces). `make canary` builds into its own derived data (never `AltTab/build`). It signs the test host with the local identity, so the Accessibility and Screen Recording grants of `AltTab Local Dev` apply.

## Results

- pass: the assumption holds on this macOS.
- `MACOS CHANGED <id> (<title>): <key>: expected … on macOS <N>.x, observed <key>=… on macOS <version>. Depends: …. Trace: <file>.`: macOS no longer behaves as AltTab assumes. Read `Depends` for the code that relies on it.
- skipped with `canary setup: …`: the canary could not set up (no AX grant, one Space, a disruptive canary without `DISRUPTIVE=1`, Screen Recording granted for A9). A skipped canary never counts as green.
- skipped with `canary inconclusive: …`: own windows cannot answer the question (A5, below).

Each run writes `~/Library/Logs/AltTab/canary/<time>-canary.jsonl` (trace schema v1, `source: canary`): one `mark` per canary with its verdict and the observed values (IDs and timings only).

## Expectations

`CanaryExpectations/macos-<major>.json` per macOS major. A run on a major without a file checks against the newest file and says so. Confirm the results, then copy the file to the new major (founder answer 8: add a file on upgrade, never backfill). Keys starting with `max_` are upper bounds; other keys must be equal. Observed values with no expectation are only recorded.

## Limits

- **AX on our own windows is in-process.** AppKit answers it on the calling thread, not through the IPC path AltTab uses for other apps. So A1, A12 and A4 run their AX calls on main. A first version made the calls off main, and AppKit trapped in `-[NSWindow deminiaturize:]`.
- **A5 is inconclusive with own windows.** On macOS 26.7.3, remote-token discovery finds no window of the test host, even on the current Space (0 elements). The 07-12 unit test `testRemoteTokenDiscovery_findsAKnownWindowOfThisProcess` fails the same way when the host is trusted; it is skipped in normal runs because the default test host is not trusted. Answering A5 needs a helper process we own, or a check against another app.
- **A10 uses a stopped `/bin/sleep`, not a stopped GUI app.** That proves the call is bounded, but not the slow path of a hung app.
