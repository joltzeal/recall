<p align="center">
  <img src="Sources/RecallDesignSystem/Resources/Recall.png" width="112" height="112" alt="Recall app icon">
</p>

<h1 align="center">Recall</h1>

<p align="center">
  English · <a href="README.zh-CN.md">简体中文</a> · <a href="https://github.com/joltzeal/recall/releases/latest">Download for macOS</a> · <a href="#screenshots">Screenshots</a> · <a href="LICENSE">MIT License</a>
</p>

Recall is a native, local-first macOS app for picking up a project where you left off. Link a folder on your Mac to its tasks, Markdown notes, documents and bookmarks. Before switching projects, record what you finished and what to do next.

When you return, press **⌘K** and search for a project name, part of a path or a phrase from your notes. Open the project to review its progress history, turn the next step into a task or jump back to the folder in Finder.

![Recall dashboard with the day's schedule, task progress, recent projects, notes and bookmarks](.github/images/dashboard-en.webp)

## Features

- **Projects** — Link local folders, track milestones and compare document revisions.
- **Tasks** — Schedule work in Today and Plan, move tasks across a board and review timelines.
- **Notes** — Capture a thought from the menu bar, edit Markdown, attach screenshots and restore previous versions.
- **Bookmarks** — Save links, text and files. Organize by project, folder or tag and search across your workspace.
- **Dashboard** — Arrange widgets for schedules, world clocks, timers and habits.
- **Optional services** — Connect a local Magpie gateway for AI features or install plugins for credentials and site monitoring.

## Screenshots

These views follow a sample project, *Tidepool Field Guide*. Select an image to view it at full size.

| Task board | Gantt chart |
| :---: | :---: |
| [![Illustration and printing tasks grouped by status](.github/images/kanban-en.webp)](.github/images/kanban-en.webp) | [![Overlapping fieldwork and illustration tasks on the project timeline](.github/images/timeline-en.webp)](.github/images/timeline-en.webp) |

### Markdown notes

[![A field journal entry with tags, a quotation and a checklist for the next visit](.github/images/notes-en.webp)](.github/images/notes-en.webp)

## Install

Recall requires macOS 14 or later. For Apple silicon, download the disk image and matching `.sha256` file from [GitHub Releases](https://github.com/joltzeal/recall/releases). If a release is unavailable, [build from source](#build-from-source).

Verify the image in the download folder.

```sh
shasum -a 256 -c Recall-*.dmg.sha256
```

Open the disk image and drag **Recall** to **Applications**. The build uses an ad hoc signature. macOS may require approval in **System Settings → Privacy & Security** on first launch.

Open **Settings → General → Language** to choose English, Simplified Chinese or the system default. Reopen Recall after changing languages. English is the fallback.

## Getting started

1. Drag a local folder into **Projects** and add a task for today.
2. Press **⌥⌘N** in any app while Recall is running. Write a note and save it with **⌘Return**. Use **Inbox** to assign unfiled items to a project.
3. Open the project and choose **Log progress**. Fill in **Progress** and **Next step**, then save with **⌘Return**.
4. The next time you open the project, click **+** beside the next step to create a task.

To install an optional plugin, open **Settings → Plugins → Add plugin file** and review the permissions. The repository includes [Credentials](plugins/credentials/Credentials.recallplugin) and [Sites](plugins/sites/Sites.recallplugin) manifests.

## Data and network access

The workspace database lives at `~/Library/Application Support/Recall/workspace.sqlite`. Development builds use the same location. Quit Recall before copying the entire workspace folder for a backup.

Web retrieval, site monitoring, model requests and update checks use the network. Review the selected materials and automation settings before enabling AI tasks. Configure providers and keys in Magpie and choose models in Recall. The gateway uses loopback port `3425` by default. Development builds accept `RECALL_MAGPIE_PORT` and `RECALL_MAGPIE_TOKEN` from the launch environment.

## Build from source

Use Xcode 27 with its bundled Swift toolchain and Python 3. Open [Package.swift](Package.swift) in Xcode or run the following commands from the repository root. SwiftPM fetches the pinned dependencies on the first build.

```sh
swift package resolve
python3 Scripts/check-boundaries.py
swift test
swift test --package-path plugins/nexus-vault
zsh Scripts/package.sh release
```

The app is written to `.build/Recall.app`. For a development run, use `swift run Recall`. To test the English interface, run `RECALL_LANGUAGE=en swift test`. Use `zh-Hans` for Simplified Chinese.

| Directory | Contents |
| --- | --- |
| [Sources](Sources/) | Swift modules, UI components and localized resources |
| [Tests](Tests/) | Feature and integration tests |
| [plugins](plugins/) | Plugin sources, native adapters and host manifests |
| [Packaging](Packaging/) | Application metadata, permission descriptions and icons |
| [Scripts](Scripts/) | Architecture checks and macOS packaging |

## Releases and updates

GitHub Actions checks commit authorship, runs the tests in both languages and builds the app on pushes and pull requests. Push a stable tag in the form `vMAJOR.MINOR.PATCH` to publish a GitHub Release with the DMG and SHA-256 checksum. The tag supplies the app version. The workflow embeds the current GitHub repository as the update source. [Build workflow](.github/workflows/build.yml)

In **Settings → Software updates**, click **Check for updates** and then **Install and restart**. Recall downloads the latest stable disk image for this Mac, verifies its size, SHA-256 digest, app identity and code signature, then swaps the app in place. The current process exits after the new app launches. If launch fails, Recall restores the previous version. Run Recall from a writable folder and save drafts before updating. The current release uses ad-hoc signing, so authenticity relies on the configured GitHub repository and its release metadata.

Local packages default to GitHub Releases for joltzeal/recall. Set `RECALL_REPOSITORY` to another public repository in `owner/repository` format to override the source. To build a disk image, run `RECALL_DMG=1 zsh Scripts/package.sh release`. Local builds use the version in [Info.plist](Packaging/Info.plist) unless `RECALL_VERSION` is set. Disk images are written to `.build/distribution/`.

## Author

[joltzeal](https://github.com/joltzeal)
