# Changelog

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
