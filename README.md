![Puzz. Agents code. Puzz cleans up.](docs/images/puzz-header.png)

# Puzz

Puzz is a native macOS menu bar app that shows where disk space goes and clears eligible caches left by apps, developer tools and AI agents.

Run a few agents in parallel, reinstall dependencies and repeat a test suite. The work can finish long before the files disappear. Puzz separates **what takes up space** from **what it can clean**. A folder appearing in the storage report never authorizes its removal.

[Website](https://puzz.404bus.com/) · [Download the preview](https://github.com/doublelikefish/Puzz/releases/tag/v0.2.6) · [User guide](docs/guide.md) · [Build from source](docs/building.md) · [Release notes](CHANGELOG.md)

## Download v0.2.6

**Public preview for macOS 13 Ventura or later.** Both ZIPs are ad-hoc signed and have not been notarized by Apple. macOS may block them. If you prefer to build the app yourself, follow the [build guide](docs/building.md).

### Homebrew

If you use [Homebrew](https://brew.sh/), install from the [Puzz maintainer’s tap](https://github.com/doublelikefish/homebrew-tap). The [cask](https://github.com/doublelikefish/homebrew-tap/blob/main/Casks/puzz.rb) selects the ZIP for your Mac and checks its SHA-256. The same macOS signing limitations apply.

```sh
brew install --cask doublelikefish/tap/puzz
```

For future updates, run `brew update` followed by `brew upgrade --cask doublelikefish/tap/puzz`.

### Direct download

| In Apple menu → About This Mac | Download | Verification |
| --- | --- | --- |
| Chip shows Apple M series | [Apple silicon · arm64](https://github.com/doublelikefish/Puzz/releases/download/v0.2.6/Puzz-0.2.6-arm64.zip) | Cross-compiled. Hardware testing pending. |
| Processor shows Intel | [Intel · x86_64](https://github.com/doublelikefish/Puzz/releases/download/v0.2.6/Puzz-0.2.6-x86_64.zip) | Run on an Intel Mac with macOS 14.8.1. |

[SHA-256 checksums](https://github.com/doublelikefish/Puzz/releases/download/v0.2.6/SHA256SUMS.txt) · [Apple’s guide to opening apps safely](https://support.apple.com/en-us/102445)

Extract the ZIP, move **Puzz.app** to Applications and launch it. Look for the terminal and star in the menu bar. Puzz opens without a Dock window.

If macOS cannot verify Puzz, read the [illustrated first-open guide](https://puzz.404bus.com/en#first-open). Only open the app if you trust its source and have verified the download. Stop if macOS reports damage or malware.

## What changed in 0.2.6

- **See why files were kept.** Puzz distinguishes running apps, open files, recent changes and protected data. It rechecks after a relevant app quits without starting a cleanup.
- **Find more storage.** Inspect other cache folders, select a folder to measure or look for build and test output. These observations are read-only.
- **Keep verified results.** A partial scan still shows verified amounts. The separate **Clean verified items only** action stays limited to the files behind that estimate.

## A first cleanup

1. **Check the estimate.** Click the menu bar icon. The free space on your disk and the estimated cleanup amount are separate readings.
2. **Choose the scope.** In **Settings → Cleanup scope**, select the categories and owners to include. For just one tool, open **Storage → AI Agent**, expand the agent and choose **Clean this agent only**.
3. **Clean and review.** **Clean Up** starts immediately. Eligible files are deleted directly, without a second prompt or a trip to the Trash. Open **History** for results, skipped sources and the change in available space.

Puzz checks for recent changes, running tools, open files and locks. It skips uncertain sources. It never force-quits an app or requests administrator privileges. The [scope guide](docs/guide.md#what-puzz-can-clean) covers the shared uv maintenance exception and the limits of the checks.

## Three ways to see the same work

| Thermal Printer | Scatter | Classic |
| :---: | :---: | :---: |
| ![Thermal receipt with a patterned cache strip](docs/images/popover.png) | ![Colored cache segments ending in a trail of particles](docs/images/scatter.png) | ![Compact paper summary with a conventional bar](docs/images/classic.png) |

These are native app screenshots using sample files. Try the animations under **Settings → General → Preview** without running a cleanup.

## When the disk still looks full

A shared npm cache, a project’s `node_modules`, build outputs and test reports can take up more room than the caches you can clear. Choose **Storage → Check home folder** for a read-only ranking of large folders. Projects, sessions, credentials, memories, models and browser profiles stay out of the cleanup set.

Puzz keeps its measurements and recent cleanup history on your Mac. No account or cloud service is required. The interface follows macOS or your selection of English, Simplified Chinese, Traditional Chinese, Japanese, Korean, French, Russian, Spanish or Arabic.

[How storage and privacy work](docs/guide.md) · [Report a problem](https://github.com/doublelikefish/Puzz/issues)
