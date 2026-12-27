<img src="images/puzz.png" width="80" height="80" alt="Puzz app icon">

# Using Puzz

A 256 GB Mac mini and a 1 TB development Mac can run into the same problem. Package downloads, parallel agent runs and repeated tests leave files in different places. Start with the estimate and use the storage view to investigate anything left over.

## Find Puzz

Open **Puzz.app** and click the terminal with the four-point star in the menu bar. The first scan measures supported sources. Puzz refreshes the disk reading every 15 seconds without cleaning anything.

In **Settings → General** you can choose free space, the cleanup estimate or the icon alone. The visual theme does not change which files are eligible. The Thermal Printer housing can follow the system or use a light or dark finish. **Preview** runs a local example.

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

## Read the receipt

**Removed** counts allocated bytes of files removed. **Free space change** compares the disk before and after the run. Other apps can write data at the same time, and shared APFS storage can affect the result. The two numbers can differ, even in sign.

![A sample history entry with removed bytes, free-space change and skipped sources](images/history.png)

Open a skipped group for its reason. If something is in use, wait until the work finishes and check again. **Done** dismisses the receipt. It does not repeat the cleanup.

## Investigate a larger folder

**Storage → Check home folder** ranks large directories using file metadata. This bounded survey can return partial results. It cannot add a folder to the cleanup plan. For example, test screenshots or coverage reports inside a project need review in that project.

## Local data and privacy

Puzz reads local metadata, supported tool registrations and process or open-file information to determine ownership and activity. It may ask a locally installed Orca CLI which providers are available. It does not send a disk inventory to a server.

The app keeps up to 40 scan summaries and 20 cleanup records in `~/Library/Application Support/DiskPilot/`. The original directory name is retained for upgrades. Settings use the app’s local preferences. Reports can include source locations and tool names. Remove personal information before sharing a screenshot or diagnostic output.

[Back to Puzz](../README.md)
