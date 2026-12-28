# TreeRing

TreeRing shows what fills a Mac disk as a ring map, and helps you delete what you no longer need.
It does the same job as DaisyDisk, but it is an original app: its own name, icon, colours, layout, wording and code.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/map-dark.png">
  <img src="docs/map.png" alt="TreeRing showing a 386 GB disk: a list of folders on the left and a ring map on the right">
</picture>

| Pick a disk or folder | Five seconds to change your mind |
|---|---|
| <img src="docs/home.png" alt="List of three disks with gauges showing how full they are"> | <img src="docs/countdown.png" alt="Three collected items fade in the map while the tray counts down before deleting"> |

The files in these pictures are invented.

Needs macOS 13 or later. Runs on Apple silicon and Intel. English only.

## Install

1. Download `TreeRing-1.0.1.dmg` from the Releases page, open it and drag TreeRing to Applications.
2. Open it. On another Mac, macOS will block it the first time, because the app has no Apple developer signature: go to System Settings > Privacy & Security and click **Open Anyway**.
3. For complete results, turn on Full Disk Access for TreeRing (its Settings window shows how), then open the app again.

Deleted files are **gone for good** unless you turn on "Move to Trash" in Settings. You always get five seconds to cancel.

## Compared with DaisyDisk

| | TreeRing |
|---|---|
| Disk list, live free space, starred folders, several scans at once | Yes |
| Ring map, list, zoom, keyboard, trackpad, Quick Look, Show in Finder | Yes |
| Package contents, small items, CSV export, folder rescan | Yes |
| Collect, review, delete with five seconds to cancel | Yes |
| Hard links and full APFS copies counted once | Yes |
| Hidden, reclaimable and snapshot space | Yes |
| Scan as administrator | Yes, one mode (no separate "quick" one) |
| Move to Trash instead of deleting | Yes |
| Dropbox, Google Drive, OneDrive and Box accounts | **No**, only their folders on this Mac. Needs a developer account with each service |
| Deleting files that need administrator rights | **No**, they are reported and left alone |
| Other languages (DaisyDisk has 14) | **No** |
| Automatic updates | **No** |
| Apple signature and notarization | **No**, needs a paid Apple Developer account |

## Not tested

These are built but not confirmed to work, because they need a password, a permission or other hardware:

- Scan as administrator: it failed in 1.0. The cause is fixed in 1.0.1, but a complete scan is not confirmed yet
- Deleting snapshots and freeing reclaimable space
- A complete startup disk scan with Full Disk Access
- Network disks, a real Intel Mac (the Intel version does start under Rosetta), and macOS versions older than the one it was built on
- Dragging and Quick Look by hand

## For developers

    swift test                             # all tests; makes small temporary disk images
    TREERING_HEAVY=1 swift test -c release -Xswiftc -enable-testing --filter HeavyTests
    TREERING_SHOTS=docs TREERING_DEMO=1 swift test --filter DemoTests    # makes the pictures above again
    packaging/build.sh                     # makes dist/TreeRing.app and dist/TreeRing-1.0.1.dmg

| Folder | Content |
|---|---|
| `Sources/ScanCore` | Scanner, disk information, protection rules, deleting. No interface code |
| `Sources/TreeRingUI` | The interface |
| `Sources/TreeRing`, `Sources/treering-scan` | The app, and the command-line scanner used for administrator scans |
| `packaging` | Icon, app information, build script |

The plan with all tasks is in `PLAN.md`.

## License

MIT, see [LICENSE](LICENSE).
