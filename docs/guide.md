<img src="images/puzz.png" width="80" height="80" alt="Puzz app icon">

# Using Puzz

A 256 GB Mac mini and a 1 TB development Mac can run into the same problem. Package downloads, parallel agent runs and repeated tests leave files in different places. Start with the estimate and use the storage view to investigate anything left over.

## Find Puzz

Open **Puzz.app** and click the terminal with the four-point star in the menu bar. The first scan measures supported sources. Puzz refreshes the disk reading every 15 seconds without cleaning anything.

In **Settings → General** you can choose free space, the cleanup estimate or the icon alone. The visual theme does not change which files are eligible. The Thermal Printer housing can follow the system or use a light or dark finish. **Preview** runs a local example.

## Read the two columns in 0.2.7

**Used** shows measured disk allocations. **Cleanable** counts the
independently verified sources included in your current selection.
For example, a running editor and an idle editor can both have cached
extension downloads. Puzz keeps the running editor’s files. Only the idle
editor’s verified downloads can contribute to Cleanable. Open a category
to inspect the individual owners. The expanded agent action covers all
that agent's dedicated categories, independent of general exclusions.

An incomplete count shows a lower bound or a dash. A dash is unknown.
A zero means no eligible data was found. Unassigned storage, additional
discoveries and manual surveys stay separate from the category totals.
Shared stores are measured but do not add bytes to the estimate. The
possible yield of uv maintenance is unknown until it finishes.

## What Puzz can clean

| Source | Behavior |
| --- | --- |
| Recognized desktop apps | Only specific cache subfolders are candidates. Accounts, cookies, settings and persistent application data are excluded. |
| Developer tools | Some cached extension installers qualify. A shared npm store is measured only. Project dependencies and build output stay in place. |
| AI agents | Recognized dedicated caches and optional dedicated temporary files can qualify. Each registered agent is checked separately. |
| Shared uv cache | General cleanup can invoke the installed tool’s normal `uv cache prune` command after additional identity and inactivity checks. Its potential yield is excluded from the estimate. Single-agent cleanup cannot invoke it. |
| Unknown, shared or ambiguous ownership | Puzz keeps these files. A matching name or a large size alone never makes a source eligible. |

To adjust general cleanup, use the switches in **Settings → Cleanup scope**. Providers, bots and other apps are grouped separately. An individual agent action is independent of these general switches. Turning off dedicated agent temporary files in **Advanced** restricts both actions.

![Category and owner controls in Puzz Settings, shown with sample files](images/cleanup-scope.png)

## Before pressing Clean Up

Both actions can delete files immediately. Keep backups of work you care about. If you are unsure about a tool, leave its category out of the cleanup. Puzz does not empty the Trash, remove arbitrary temporary folders or offer a general-purpose file deleter.

The cleaner requires a recent scan tied to the same home directory. An outdated result can trigger one read-only refresh on the same click. A missing agent or incomplete scope stops that request. Puzz rechecks recognized paths and file identities and skips busy sources, open files, locks, recent changes within 24 hours, links and unverifiable entries. A scan or a timer alone cannot start a cleanup.

Only a verified local source is eligible. External drives, projects, agent sessions and memories, models, browser profiles, Docker data, virtual machines, videos, swap and snapshots are excluded.

A displayed selection expires after at most 90 seconds. When Puzz
refreshes it on a click, new files and newly idle sources cannot join
that click. A changed tree is skipped. Check the new estimate before
choosing another cleanup.

Even inside a recognized cache, indicators of source code, projects,
login material, databases, documents, model weights, archives or media
protect the entire source. File names and metadata cannot identify every
possible payload. Keep backups and exclude any tool you are unsure of.

## When a cache becomes eligible

Closing a window may leave the app or a helper running. Puzz keeps
that owner's caches while it runs. Eligible caches belonging to other
apps can still be cleaned. When there is no eligible data but Puzz found
files, choose **See why** in the menu or open **Storage**.

| Reason | What to expect |
| --- | --- |
| Check after quit | Finish your work and quit normally. Puzz rechecks after the app and its helpers finish. An app can write new files when it quits. |
| File or lock in use | Another process may still hold a file. Check again after the task finishes. |
| Recently changed | Puzz waits more than 24 hours from the newest change anywhere in that cache. A later write restarts the wait. Restarting the Mac does not shorten it. |
| Protected or unverified | Even an idle cache can contain protected items, links, or unverifiable data. Quitting an app alone cannot make those safe. |
| View only or excluded | Puzz does not delete these files in the current selection. Shared storage figures do not predict a cleanup result. |

The automatic checks only refresh the display. If a tool restarts or
changes its cache between the check and your click, the final validation
can skip that source. You must click a cleanup action to remove anything.

## Read the receipt

**Removed** counts allocated bytes of files removed. **Free space change** compares the disk before and after the run. Other apps can write data at the same time, and shared APFS storage can affect the result. The two numbers can differ, even in sign.

![A sample history entry with removed bytes, free-space change and skipped sources](images/history.png)

Open a skipped group for its reason. If something is in use, wait until the work finishes and check again. **Done** dismisses the receipt. It does not repeat the cleanup.

## Investigate a larger folder

### Other cache locations

After the regular check, Puzz looks for other cache directories in the
background. Go to **Storage → Other cache folders**. The first three
entries show the largest observations. Expand a row to see its path,
file count and how Puzz found it. The list contains up to 30 entries.
The menu can show a shortcut when observations total 100 MB or more.
Warnings and the current receipt take priority over this shortcut.

Puzz looks inside common cache containers, tool directories and app
support folders. It can also follow cache locations passed to the app
by the system. An app launched from Finder may not inherit your shell's
environment variables. Use **Storage → Choose folder** for a custom
folder in your local home directory. The selection stays in memory.
Puzz cannot follow a symbolic link or cross into a different volume.

The additional check is bounded and can finish with a partial result.
It does not authorize deletion. The standard estimate still includes
only eligible sources in the original cleanup catalog. If one of those
could not be verified, choose **See why**. When verified files remain,
**Clean verified items only** limits that click to their displayed scope.

### Check the home folder

**Storage → Check home folder** ranks large directories using file metadata. This bounded survey can return partial results. It cannot add a folder to the cleanup plan. Expand **Build and test output** to see locations such as
`coverage`, `test-results`, `.pytest_cache` and `.next/cache`. A matching
folder name is only a hint. These numbers are included in the larger
parent folders. Review files in their owning project before deciding
what to keep.

## Local data and privacy

Puzz reads local metadata, supported tool registrations and process or open-file information to determine ownership and activity. It may ask a locally installed Orca CLI which providers are available. It does not send a disk inventory to a server.

The app keeps up to 40 scan summaries and 20 cleanup records in `~/Library/Application Support/DiskPilot/`. The original directory name is retained for upgrades. Settings use the app’s local preferences. Reports can include source locations and tool names. Remove personal information before sharing a screenshot or diagnostic output.

[Back to Puzz](../README.md)
