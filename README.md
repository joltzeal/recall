# Recall

English · [简体中文](README.zh-CN.md)

Recall is a local-first personal workspace for macOS. Keep project notes, tasks, documents and saved links together. Open a project to see where you left off, what changed and what to do next.

## Features

- **Projects** — Link local folders, track milestones and compare document revisions.
- **Tasks** — Schedule work in Today and Plan, move tasks across a board and review timelines.
- **Notes** — Capture a thought from the menu bar, edit Markdown, attach screenshots and restore previous versions.
- **Bookmarks** — Save links, text and files. Organize by project, folder or tag and search across your workspace.
- **Dashboard** — Arrange widgets for schedules, world clocks, timers and habits.
- **Optional services** — Connect a local Magpie gateway for AI features or install plugins for credentials and site monitoring.

## Install

Download the Apple silicon disk image and matching `.sha256` file from this repository’s **Releases** tab. Recall requires macOS 14 or later. In the download folder, verify the image using the matching checksum filename.

```sh
shasum -a 256 -c Recall-*.dmg.sha256
```

Open the disk image and drag **Recall** to **Applications**. The build uses an ad hoc signature. macOS may require approval in **System Settings → Privacy & Security** on first launch.

Open **Settings → General → Language and updates** to choose English, Simplified Chinese or the system default. Reopen Recall after changing languages. English is the fallback.

## Getting started

1. Create a project or drop a local folder into Projects.
2. Add a task and schedule it for today. Capture notes or bookmarks from the menu bar.
3. Open Inbox to assign unfiled records to projects. Search by title, content or tag.
4. To install an optional plugin, open **Settings → Plugins → Add plugin file** and review the permissions. The repository includes [Credentials](plugins/credentials/Credentials.recallplugin) and [Sites](plugins/sites/Sites.recallplugin) manifests.

## Data and network access

The workspace database lives at `~/Library/Application Support/Recall/workspace.sqlite`. Development builds use the same location. Quit Recall before copying the entire workspace folder for a backup.

Web retrieval, site monitoring, model requests and update checks use the network. Review the selected materials and automation settings before enabling AI tasks. Configure providers and keys in Magpie and choose models in Recall. The gateway uses loopback port `3425` by default. Development builds accept `RECALL_MAGPIE_PORT` and `RECALL_MAGPIE_TOKEN` from the launch environment.

## Build from source

Use macOS with Xcode 26.4 or newer, Swift 6.3 or newer and Python 3. Open [Package.swift](Package.swift) in Xcode or run the following commands from the repository root. SwiftPM fetches the pinned dependencies on the first build.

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

GitHub Actions checks commit authorship, runs the tests in both languages and builds the app on pushes and pull requests. The repository accepts commits from the author listed below. Push a stable tag in the form `vMAJOR.MINOR.PATCH` to publish a GitHub Release with the DMG and SHA-256 checksum. The tag supplies the app version. The workflow embeds the current GitHub repository as the update source. [Build workflow](.github/workflows/build.yml)

In **Settings → General**, click **Check for updates**, then **Download update**. Recall checks the latest public stable release, downloads the matching disk image and verifies its size and SHA-256 digest. Finder shows the verified image. Quit Recall, open the image and replace the app in Applications.

To build a disk image locally, set `RECALL_REPOSITORY` to the public GitHub repository in `owner/repository` format and run `RECALL_DMG=1 zsh Scripts/package.sh release`. Local builds use the version in [Info.plist](Packaging/Info.plist) unless `RECALL_VERSION` is set. Disk images are written to `.build/distribution/`.

## Author

[joltzeal@gmail.com](mailto:joltzeal@gmail.com)
