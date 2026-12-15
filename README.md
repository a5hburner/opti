# Opti

A native macOS cleaner and performance monitor (SwiftUI, Swift Package Manager).

## Download

**[Download the latest Opti.zip](../../releases/latest)**

Requirements: a Mac with Apple silicon (M1 or newer) running macOS 14 Sonoma or later.

1. Unzip `Opti.zip` and drag **Opti** into your **Applications** folder.
2. Open it. The first time, macOS says it can't verify the app, because Opti isn't signed with an Apple Developer ID yet. Click **Done**.
3. Open **System Settings → Privacy & Security**, scroll down, click **Open Anyway** next to the Opti message, and confirm.

After that it opens normally.

## Features

| Screen | What it does |
|---|---|
| **System Junk** | Finds app caches, logs, browser caches, Xcode leftovers, device backups; shows Trash size |
| **Large & Old Files** | Finds big files in your home folder, filtered by size, last-opened age and kind |
| **Uninstaller** | Removes an app plus its leftovers in `~/Library` (support files, caches, prefs, containers…) |
| **Updater** | Finds newer versions of your App Store apps and apps with a Sparkle update feed, lists pending macOS updates, and shows which apps update themselves |
| **Performance** | Live CPU, memory, disk, memory pressure and swap, temperature, disk and network activity, top processes (quit / force quit your own) |
| **Speed Up** | Maintenance tasks (flush DNS, free memory, rebuild Open With, clear Quick Look and font caches, thin Time Machine snapshots, reindex Spotlight) and startup items (open at login, user and system-wide background items) |
| **Toolbox** | 22 tools. Mac chores: Disk Map, Find Duplicates, Organize Downloads (with undo), Keep Awake, Hidden Settings. Video & audio: compress, convert, trim, video to GIF, extract and convert audio. Images: convert, compress, resize, remove location, remove background, make app icon. PDF: merge, images to PDF, split, compress, remove details. Results are saved as new files next to the originals |
| **Protection** | Shows whether Gatekeeper, XProtect, the firewall, FileVault and System Integrity Protection are on, and how to fix any that aren't |

Every removal lets you choose **Move to Trash** (default, reversible) or **Delete Permanently**, always asks first,
and is logged to `~/Library/Logs/Opti/removals.log`. To check for updates, Opti sends the IDs of your App Store apps to Apple's App Store lookup service and contacts the update feed of apps that have one. Tasks that need administrator rights use macOS's own password
prompt; Opti never sees your password.

## Build & run

```bash
scripts/build_app.sh      # → build/Opti.app
open build/Opti.app
swift test                # unit tests
```

Only Command Line Tools are required. Note: the `@State` macro needs full Xcode, so views use the
`State` type directly (`State(initialValue:)` + `.wrappedValue` / `.projectedValue`).

## Safety
All deletes go through `Sources/OptiCore/Remover.swift`, which checks `SafetyRules.swift`:
only paths inside your home folder or `/Applications`, never system folders, Keychains, Mail, Messages,
iCloud Drive, Photos, `.ssh`, standard home folders themselves, Apple apps, or anything a symlink points outside of.

## Full Disk Access
Some locations (Safari cache, Trash, some containers) need Full Disk Access. Opti shows a banner with a
button to the right Privacy pane; add Opti there and relaunch.
