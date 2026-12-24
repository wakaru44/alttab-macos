# Local signing (personal use, not distribution)

AltTab is a personal tool and is never distributed, so there is no Developer ID, notarization or
updater. The only signing concern is that macOS (TCC) remembers the Accessibility and Screen Recording
grants across rebuilds. An ad hoc signature changes on every build, so macOS treats each build as a new
app and drops the grants.

Fix: a self-signed code-signing certificate named `AltTab Local Dev` in the login keychain (created
2026-12-21, valid 10 years). `make build` and `make build-debug` sign with it when it is present
(see `SIGN_ARGS` in the Makefile); tests and CI stay ad hoc. The app's designated requirement becomes
`identifier "..." and certificate leaf = H"<cert hash>"`, which stays the same across rebuilds.

- The certificate is not trusted system-wide, and does not need to be: `codesign` signs with it and TCC
  keys the grant on the leaf hash.
- First build signed with it: grant Accessibility (and Screen Recording) once more; later rebuilds keep it.
- Check: `security find-identity -p codesigning | grep "AltTab Local Dev"` and
  `codesign -d -r- AltTab/build/Build/Products/Debug/AltTab.app`.
- Remove: delete the `AltTab Local Dev` certificate and its key in Keychain Access; builds fall back to ad hoc.
