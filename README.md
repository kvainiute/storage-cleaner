# Storage Cleaner

Minimal native macOS (14+) app for checking disk usage and freeing space.

- **Disk overview**: used / free space on the startup volume.
- **Cleanup**: caches, logs, Trash, Xcode data and package-manager caches, broken down per
  app/tool/project with a low/medium/high impact rating and what deleting it costs.
  Bulk clean only removes low-impact items and skips caches of running apps.
- **Docker**: disk usage by images, containers, volumes and build cache, the Docker Desktop
  disk image size, and prune/remove actions that show the exact `docker` command first.
- **Large files**: lists files over 100 MB in your home folder (skips `~/Library` and the
  Trash). You can show them in Finder or move them to the Trash.

## Install

Requires macOS 14 or later.

### Download

Download `StorageCleaner.zip` from the [latest release](https://github.com/kvainiute/storage-cleaner/releases/latest)
(Apple Silicon only), unzip it and move `StorageCleaner.app` to `~/Applications` or `/Applications`.

The app isn't notarized, so macOS blocks it the first time you open it. Go to System Settings ›
Privacy & Security and click **Open Anyway**, or run:

    xattr -dr com.apple.quarantine ~/Applications/StorageCleaner.app

### Build from source

Requires the Xcode Command Line Tools (Swift 5.9+). If you don't have them, run
`xcode-select --install`.

    git clone https://github.com/kvainiute/storage-cleaner.git
    cd storage-cleaner
    ./build.sh
    cp -R build/StorageCleaner.app ~/Applications/

Then open Storage Cleaner from `~/Applications` (or copy it to `/Applications` instead).
To update, pull the latest changes and repeat the last two steps.

## Development

    swift run      # run without bundling
    swift test     # run the tests

To see the size of the Trash, grant the app Full Disk Access (System Settings › Privacy & Security).
The build is ad-hoc signed, so you have to grant access again after each rebuild.
