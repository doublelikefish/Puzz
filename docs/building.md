# Build Puzz on macOS

The public preview targets macOS 13 and later. Use a Mac with Swift 6 and a macOS SDK. The Intel preview was built using Swift 6.0.3 and SDK 15.2. There are no third-party Swift package dependencies.

## Build and test

From the repository root, use a private scratch directory and two build jobs.

```sh
scratch="$(mktemp -d "${TMPDIR:-/tmp}/PuzzBuild.XXXXXXXX")"
swift build --scratch-path "$scratch" -j 2
swift test --scratch-path "$scratch" -j 2 --disable-xctest --no-parallel
```

The Swift Testing suites create disposable homes, cache samples and state directories. Some tests remove synthetic files. Never point cleanup tests at your actual home or a live application's data.

The executable target and library retain the names `DiskPilot` and `DiskPilotCore` for compatibility. The menu bar product is **Puzz**.

## Make a local app bundle

```sh
Packaging/package.sh
```

The script runs the tests, makes a release build for the current Mac, converts the app artwork, bundles all nine languages, signs the bundle ad hoc and checks the architecture and deployment target. The last line reports the location of the staged `Puzz.app`. It does not install or launch the app.

On SDKs prior to 26, the supported control style is the SwiftUI capsule. A modern build can use native glass controls when both the SDK and running macOS support them. Use `Packaging/package.sh legacy` or `Packaging/package.sh modern` to require the respective SDK branch.

## Exercise a disposable home

To inspect the menu without scanning your home, set all three overrides for this process. Close any other test instance first.

```sh
fixture="$(mktemp -d "${TMPDIR:-/tmp}/PuzzExample.XXXXXXXX")"
mkdir -p "$fixture/home" "$fixture/apps" "$fixture/state"
DISKPILOT_HOME="$fixture/home" \
DISKPILOT_APPS_DIRS="$fixture/apps" \
DISKPILOT_STATE_DIR="$fixture/state" \
"/path/to/Puzz.app/Contents/MacOS/Puzz"
```

Replace the executable path with the one inside the staged app. An empty fixture should show that nothing is available to clean. Choose **Settings → General → Preview** to try the built-in sample.

## Source layout

- `Sources/DiskPilot/` contains SwiftUI views, AppKit integration and receipt animation.
- `Sources/DiskPilotCore/` contains the catalog, measurement, safety checks, cleanup transactions, state and translations.
- `Sources/DiskPilotProbe/` contains the read-only diagnostic tool. It accepts `scan` and `scan --json` and exposes no cleanup command.
- `Tests/DiskPilotCoreTests/` contains fixture, application state and layout tests.

The diagnostic output may identify applications or local folders. Redact private details before sharing it.

[Back to Puzz](../README.md)
