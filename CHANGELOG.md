# Changelog

## [0.2.7](https://github.com/doublelikefish/Puzz/releases/tag/v0.2.7) · Public preview (build 18)

- Compare occupied space with eligible cleanup per category. Different
  apps can have different states within the same row. Inspect the owners
  for specific hold reasons and exclusions.
- Preserve occupied bytes when a category is excluded. Show partial
  measurements separately from complete zero results. Browser caches
  stay read-only under application usage.
- Refresh old open panels. A stale click can only narrow its original
  selection. New files, changed trees and newly idle owners must be
  presented before a later cleanup can act on them.
- Check for additional protected file types at scan and execution time,
  including source code, credentials, databases, media and backups.
  Never stop another app or clean automatically.

These builds are ad-hoc signed and not notarized by Apple. The Intel
build ran on macOS 14.8.1. Apple silicon hardware testing is pending.

## [0.2.6](https://github.com/doublelikefish/Puzz/releases/tag/v0.2.6) · Public preview (build 17)

- Distinguish running apps, files and locks in use, recent changes,
  protected data, exclusions and storage that is only measured.
- Show why files were kept, who owns the relevant cache and when its
  age can be checked again. Retained sizes stay out of cleanup estimates.
- Recheck after relevant apps or helpers finish, after wake and when a
  waiting period ends. These checks never delete files. Quitting and
  restarting do not override the 24-hour minimum.
- Keep independent idle apps eligible even when a different owner is busy.

- Find other cache locations and measure a selected local folder. Inspect
  build and test output in the home survey without authorizing removal.
- Keep verified amounts in a partial scan. A separate cleanup option is
  limited to the verified selection behind the displayed estimate.

This release includes the changes from the local 0.2.5 build. The ZIPs
are ad-hoc signed and not notarized. The Intel build ran on macOS 14.8.1.
Apple silicon hardware testing is pending.

## [0.2.4](https://github.com/doublelikefish/Puzz/releases/tag/v0.2.4) · First public preview

Puzz is a native macOS menu bar utility for people running AI agents, desktop apps and development tools side by side.

### In this preview

- Check free space and the estimated cleanup size from the menu bar.
- Inspect storage by application, development tool or AI agent. Review providers, bots and other apps separately.
- Select a general cleanup scope or clean one agent’s dedicated caches.
- Check large home folders in a read-only view. Review removed bytes, skipped items and the change in disk free space in History.
- Choose Thermal Printer, Scatter or Classic, with nine interface languages including Arabic.
- Open Storage, History and Settings in one window. Preview themes next to their controls, even at the minimum window size.

### Before downloading

Requires macOS 13 Ventura or later. Choose **arm64** for Apple silicon or **x86_64** for Intel in the attached ZIP files. Extract the ZIP and open **Puzz.app** from Applications. Look for the star and terminal in the menu bar.

These are **ad-hoc signed, non-notarized preview builds**. macOS may prevent them from opening. Intel has been run on macOS 14.8.1. The Apple silicon binary was cross-compiled and still needs an on-device test. The macOS 26 appearance has not been verified.

**Clean Up deletes eligible files directly.** Review the selected scope first. Shared npm caches, projects, user conversations, models and credentials are excluded. If the app cannot verify a source, it skips it. The general action can use the installed uv tool for eligible shared cache maintenance.

Read the [user guide](https://github.com/doublelikefish/Puzz/blob/v0.2.4/docs/guide.md) or [build from source](https://github.com/doublelikefish/Puzz/blob/v0.2.4/docs/building.md).

To compare both downloads with the attached checksums, save the two ZIP files and `SHA256SUMS.txt` in the same folder and run:

```sh
shasum -a 256 -c SHA256SUMS.txt
```
