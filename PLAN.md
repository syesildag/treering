# TreeRing: plan

A native macOS disk space analyzer. Same job as DaisyDisk; own name, icon, colours, layout, wording and code.
Stack: Swift 6 toolchain, AppKit + Core Animation, `getattrlistbulk` scanner, Swift Package Manager, Swift Testing.

## 1. Scan engine
- [x] 1.1 Compact file tree (arrays, not objects)
- [x] 1.2 Parallel scanner, cancel, progress, time-out
- [x] 1.3 Hard links and APFS clones counted once
- [x] 1.4 Startup disk: system + data volume, no double counting
- [x] 1.5 Command-line helper (also used for administrator scans)
## 2. Disk information
- [x] 2.1 Volumes, free / purgeable / used, disk type
- [x] 2.2 Hidden space: purgeable, other volumes, snapshots, still hidden
## 3. Deleting safely
- [x] 3.1 Protection rules (system, home, backups, volumes)
- [x] 3.2 Deleter that never follows links, checks identity, reports failures
- [x] 3.3 Collector tray with 5 second cancel
## 4. Interface
- [x] 4.1 Disk list with gauges, live free space, starred folders, drag and drop
- [x] 4.2 Ring map with zoom animation, hover, drag
- [x] 4.3 List, breadcrumbs, history, keyboard, trackpad
- [x] 4.4 Quick Look, Show in Finder, package contents, CSV export
- [x] 4.5 Settings, Full Disk Access guide, notifications
## 5. Quality
- [x] 5.1 Automated tests  - [x] 5.2 Compare with `du`  - [x] 5.3 Screenshots checked by eye
- [x] 5.4 Independent code review, fixes  - [x] 5.5 Speed and memory
## 6. Delivery
- [x] 6.1 Icon  - [x] 6.2 App bundle, universal, signed ad hoc  - [x] 6.3 DMG, mounted and launched from it

Checked on 28 December 2026. What is missing or has never been run for real is listed in `README.md`.
