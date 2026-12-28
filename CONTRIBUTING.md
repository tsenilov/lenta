# Contributing to Lenta

For a bug report, include the macOS and Lenta versions, steps to reproduce the
problem, the expected result and what happened. Use synthetic data. Review any
screenshots and logs for personal information, including window titles, device
names and local paths. Never attach clipboard history, archives, OAuth
configuration, tokens or signing keys. Follow the [security policy](SECURITY.md)
for sensitive reports.

## Build and test

Lenta uses SwiftUI and AppKit on macOS 14 or newer. The portable
[`LentaCore`](Sources/LentaCore) package also builds on Linux. Start in the
repository root with Swift 5.9 or newer and Python 3.

```sh
swift test -j 2 --filter LentaCoreTests
python3 scripts/check-localizations.py
python3 scripts/test-translations.py
```

On a physical Apple Silicon Mac with Xcode selected, compile the app and its
native tests using the macOS 27.3 SDK or later, which provides the scoped app-control API.
The deployment target remains macOS 14. The interaction test below checks selection, drag formats and
cancellation without opening windows.

```sh
swift build --build-tests
python3 scripts/test-headless-interactions.py "$(swift build --show-bin-path)/LentaMacTests.xctest"
```

### Build the app

Use a dedicated graphical session on a physical Apple Silicon Mac with
Xcode selected (macOS 27.3 SDK or later) and Python 3 available. The first build
downloads Sparkle. The tests open windows and can replace the clipboard.
From the repository root, run

```sh
bash scripts/build-app.sh
```

Wait for a successful exit before using `dist/Lenta.app`. The script also
creates the ZIP and `dist/SHA256SUMS`. Previous outputs move to
`dist/previous.*`. Keep generated files out of commits. Quit any running copy
of Lenta, move the new app to Applications and open it there.

Local builds use ad hoc signing by default and include the public update
channel. An in-app update installs the published binary, which can replace
local changes. To keep your own build, turn off **Check automatically** in
**Settings → Updates** and rebuild from source when ready. Keep macOS
protections enabled. See [Security](SECURITY.md) for verification details.

### Google Drive in development builds

The official release includes a Google OAuth Desktop app configuration at
packaging time. For a build that supports Google sign-in, developers can supply
the contents of their own Desktop app OAuth configuration in the
`LENTA_GOOGLE_DESKTOP_CLIENT` environment variable when running the build
script. Keep the configuration and all resulting account tokens out of source
files, commits, diagnostics and the shared repository. Use the same client
across your test Macs because Google Drive’s hidden app data is scoped to the
OAuth client.

A clean build without a client supports encrypted local history and offers
the official release for Google sign-in. Existing connections can continue to
use the client and authorization already saved locally.

## Choose checks for your change

- **Paste and drag.** Run `sh scripts/verify-named-paste.sh` in a graphical
  session. The test targets a separate Cocoa receiver and uses a temporary
  pasteboard. Confirm real drag and paste behavior in the target application
  with disposable content. [Manual test plan in Russian](docs/ACCEPTANCE.md).
- **Storage and sync.** Test reading an existing archive, duplicate delivery,
  cancellation and restart. Check offline use and reconnection on two Macs
  before claiming end-to-end coverage. [Architecture in Russian](docs/ARCHITECTURE.md).
- **Translations.** Follow the [catalog workflow](docs/LOCALIZATION.md) and
  check the changed views in the target language.
- **Performance.** Include a reproducible [benchmark](docs/PERFORMANCE.md),
  the workload and the versions compared.

### Updates

Test a Sparkle installation in an isolated application with a temporary
signing key and synthetic history. On Apple Silicon with a graphical login, run

```sh
swift build -c release --product Lenta --arch arm64 --scratch-path .build/arm64
products="$(swift build -c release --arch arm64 --scratch-path .build/arm64 --show-bin-path)"
python3 -IBS scripts/verify-isolated-sparkle.py "$products"
python3 -IBS scripts/test-isolated-sparkle.py
```

The test expects Sparkle to reject an invalid signature, then install the
correctly signed archive and preserve the original text and favorite across
relaunch. This covers the local test feed. Report any checks of a distributed
build separately.

## Open a pull request

Describe the user-visible change, why it is needed, the tests you ran and any
remaining gaps. Include a regression test when possible. Keep the
[license](LICENSE), [copyright notice](COPYRIGHT) and
[third-party notices](THIRD-PARTY.md) intact.

## Developer ID distribution

Run on a trusted Apple Silicon Mac with Xcode and a Developer ID Application
certificate. Use its exact identity or SHA-1 fingerprint as
`DEVELOPER_ID_IDENTITY` with `LENTA_UNIVERSAL=1 bash scripts/build-app.sh`.
Use the desktop OAuth client described above for an official build. Leave the
identity unset for a local ad hoc build. Signing never implies notarization.

Run `bash scripts/notarize-app.sh --check` to validate the release settings,
both architectures, secure timestamp and hardened runtime without uploading.
For a release, configure a local signing-machine profile with
`xcrun notarytool store-credentials`. Do not put credentials in the repository
or command history. Set `NOTARY_PROFILE` to that profile name. The profile is
used by Apple's developer tools only. Lenta's local data is independent of it.

`bash scripts/notarize-app.sh --submit` sends the signed app to Apple. Inspect
the submission status before repeating an interrupted request. Only an accepted
result that passes ticket stapling and Gatekeeper assessment produces a release
ZIP and checksum in the printed notary directory. Sign **that exact ZIP** for
Sparkle and check an upgrade from the previous release before publishing.
Keep the existing Sparkle public key. Changing the signing identity can require
macOS permissions to be granted again.

## Building with dictation

The macOS packaging script includes dictation. It downloads the pinned TinyASR
sources and Rust compiler components to the local build directory and builds
both architectures. It does not install a global toolchain or download speech
models. For a development build with the same recognition engine, run these
commands on macOS from the project root.

```sh
bash scripts/build-dictation.sh
export LENTA_DICTATION=1
swift build --build-tests
swift test --skip-build --filter Dictation
```

A plain SwiftPM development build leaves the recording controls out. The
packaged app supplies the microphone purpose string. Use the packaged app for
permission checks and an isolated profile for clipboard tests.
