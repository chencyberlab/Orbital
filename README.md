# Orbital

Lightweight, native macOS radial application launcher built with Swift, AppKit, SwiftUI, and Core Animation.

Orbital runs quietly in the menu bar (with no Dock icon or Command-Tab entry). Pressing a configurable global keyboard shortcut opens an animated circular launcher around your mouse cursor with one or more concentric rings of applications, web/file shortcuts, and virtual folders.

## Features

- **Menu bar utility (`LSUIElement`)**: Stays out of the Dock and Command-Tab switcher, even while Settings are open. Only one copy runs per settings folder: launching Orbital again (even a different copy of the app) opens the running copy's launcher instead of starting a second instance.
- **Global keyboard shortcut**: Defaults to `⌃⌥Space` (Control + Option + Space), registered via Carbon `RegisterEventHotKey` without requiring Accessibility or Input Monitoring permissions.
- **Concentric rings & pure layout engine**: Add, rename, reorder, and customize rings from inner to outer. Automatically computes non-overlapping circular geometry (accounting for hover scaling, inter-ring spacing, centre controls, and usable display bounds) with bounded auto-fitting and explicit warnings if a layout cannot fit.
- **Web, URL & file shortcuts**: Add websites (e.g. `https://facebook.com`), app URL schemes (`mailto:`, `shortcuts://`, `obsidian://`), and local files or Finder folders directly to any ring or virtual folder. Websites open in your macOS default browser; local files/folders use their native Finder icons with missing-file repair. Files and folders on network shares (SMB/AFP/NFS/automounts) are checked in the background, so a disconnected NAS never freezes the launcher or Settings. Customize shortcut icons offline with auto-generated monogram tiles, tile colours, SF Symbols, custom images, or an explicit manual **Fetch Site Icon** button in Settings (downloads once and saves locally; the launcher itself never touches the network).
- **Virtual folders**: Organize apps and shortcuts into nested virtual Orbital pages with their own rings, custom symbols or images, animated forward/back transitions, cycle prevention, and non-empty deletion confirmations. Deleting items or folders in Orbital never removes real applications or files from your Mac.
- **Keyboard first**: Type to search the current page (matches item names and shortcut domains; best match selected, others dimmed), arrow keys to move spatially, Tab to cycle, Return to open, Delete to go back, Esc to clear or close.
- **Easy targeting**: With *Select the nearest icon* (on by default) any point on the ring highlights the closest icon, so there are no dead zones between icons. Right-click an icon for Open, Copy URL/Path, Show in Finder, Hide, Quit, or Edit in Settings. Inside folders a pill on the disc shows where you are. Opening an item closes the launcher by default; turn on *Keep Orbital open after opening an item* (Settings ▸ General) to open several in a row: each opens beneath the ring, the ring keeps keyboard focus, and Esc, a click outside, the shortcut, or switching to another app closes it.
- **Customisable look**: Accent colour, Glass / Tinted / Solid background, Bloom or Zoom opening animation, optional ring guides and running-app dots, Compact / Balanced / Spacious presets, and a Folder Size option (*Fit Contents*, or *Match Main Ring* so folders open at the main ring's size with icons on the same rings; folders that need more room still grow), all with a live preview.
- **Optional side widgets**: Attach a live macOS status panel beside the main ring (Connected Wing joined to the ring with straight edges, Orbiting Wing that curves around the ring with an even see-through gap, or a Floating Card; Auto / Right / Left placement; Compact / Standard / Wide width), drawn with the same subtle rim as the ring. Choose up to 8 widgets from Battery, System (CPU & RAM, with a usage bar for each), Storage, Network Speed (download/upload arrows that brighten with traffic), CPU & Load, Memory, interactive Sound (mute toggle, live volume scrubbing, VoiceOver slider), Clock & Date, System Status (uptime, thermal state, running apps), and a Quick Bar (Displays, Mute, Network, Bluetooth, Widget Settings). Off by default and requires zero macOS permissions. Telemetry is sampled only while the launcher (or the Settings preview) is visible; slow reads (disk capacity, CoreAudio start-up) are prewarmed off the main thread so a full live tick costs ~3–4 ms.
- **Smooth native animations**: GPU-composited Core Animation entrance, exit, hover, press, and folder transitions backed by an explicit presentation state machine with transition-token cancellation for rapid shortcut toggles. Respects macOS **Reduce Motion** and **Reduce Transparency** as well as in-app motion settings.
- **Native Settings & live preview**: Configure General behaviour, interactive Shortcut recording, Rings & Folders (tree sidebar, multi-select application picker, `NSOpenPanel` browse, drag-and-drop, missing-app repair, and a non-launching live radial preview), Appearance, JSON Backup (export/import with embedded custom folder icons, reset, corrupt-file recovery), and optional user-initiated Launch at Login (`SMAppService.mainApp`). Every Settings edit supports Undo / Redo (including Reset and Import) until the Settings window closes.
- **Local-only runtime & dependency-free**: Zero third-party dependencies, zero telemetry, zero automatic or background network calls (site-icon fetching is strictly manual and opt-in from Settings), zero background polling, and versioned atomic JSON configuration.
- **Bounded resource use for long-running sessions**: Caches are size-limited and released when macOS reports memory pressure (icon, widget symbol and mask caches, the Settings picker cache, and a closed Settings window); the Settings window frees its UI when closed; automatic recovery copies of `config.json` are capped at the newest 5 per kind; custom icon files left unreferenced (e.g. by a quit while an icon editor was open) are removed at the next launch; and imported or fetched images are size-checked from their headers before decoding.

## Prerequisites

- **Hardware**: Apple Silicon Mac (`arm64`)
- **OS**: macOS 27.0 or later
- **Toolchain**: Installed Apple Xcode or Command Line Tools providing `xcrun`, `swiftc`, `codesign`, `lipo`, `vtool`, `plutil`, and a macOS 27.0+ SDK.

No `.xcodeproj`, `.xcworkspace`, `xcodebuild`, or Swift Package Manager build workflow is required.

## Build & Commands

All commands are run via the repository-root `build.sh` (can be invoked from any working directory, including paths containing spaces):

```bash
./build.sh          # Optimized release build -> dist/Orbital.app
./build.sh debug    # Debug build -> dist/Orbital.app (dSYM in .build/intermediates/)
./build.sh run      # Debug build + run using repo-local config (.build/runtime/)
./build.sh test     # Compile and run the automated test suite (.build/tests/)
./build.sh clean    # Remove repo-local generated output (.build/ and dist/)
```

### Versioning

The app version lives in the repository-root **`VERSION`** file (`MAJOR.MINOR.PATCH`, currently `0.1.1`) and nowhere else. `build.sh` validates it, stamps it into the bundle's `CFBundleShortVersionString` and `CFBundleVersion`, and generates `OrbitalVersion.current` (shown in Settings ▸ About and recorded in `config.json` and backups); the build fails if the bundle's version ever differs from `VERSION`. To release a new version, edit `VERSION` only.

The configuration file format has its own `schemaVersion`. Orbital writes the oldest schema that can represent your configuration (schema 1 unless it contains shortcuts, which need schema 2), so a configuration without shortcuts still opens in Orbital 0.1.0.

### Build Notes & Isolation

- `./build.sh run` defaults to the **debug** build and passes `--config-dir "$REPO/.build/runtime"` (and `ORBITAL_CONFIG_DIR`) explicitly so development runs never touch user configuration in `~/Library/Application Support/Orbital/`. It also checks for an already-running `Orbital` process to avoid colliding with an installed instance.
- Single-instance protection is per configuration folder (an advisory lock on `.orbital.lock`, released automatically on exit), so a `./build.sh run` dev copy using `.build/runtime/` never shares a config with your installed copy.
- `./build.sh clean` removes only `.build/` and `dist/` (which includes repo-local dev configuration under `.build/runtime/`). It preserves source files, intentional resources, and normal user configuration under `~/Library/Application Support/Orbital/`.
- All project-controlled intermediates, temporary files, logs, Swift/Clang module caches, test binaries, and staged bundles are written inside `.build/` and `dist/`. Symlinked output paths escaping the repository are rejected. Standard macOS toolchain/signing/security services (`xcrun`, `codesign`, system frameworks) may still perform OS-managed reads/writes outside the repository.
- Local builds use ad-hoc signing (`-`) by default; set `ORBITAL_CODESIGN_IDENTITY` to use a specific Apple signing identity.
- `build.sh` never invokes `sudo`, installs into `/Applications`, modifies shell profiles, or enables Launch at Login.

## Configuration Storage

| Mode | Configuration Location |
| --- | --- |
| Normal installed app | `~/Library/Application Support/Orbital/config.json` (custom folder icons in `icons/`) |
| Development (`./build.sh run`) | `<repo>/.build/runtime/config.json` |
| Automated tests (`./build.sh test`) | `<repo>/.build/tests/runtime/config.json` |
| Explicit override | Pass `--config-dir <path>` or set `ORBITAL_CONFIG_DIR=<path>` |

If `config.json` contains individually invalid values (for example an out-of-range slider value, an empty name, or an unusable shortcut), Orbital repairs just those values, keeps the original as `config.before-repair-<timestamp>.json`, and lists what it changed. If the file is unreadable or structurally invalid, Orbital preserves it as `config.corrupted-<timestamp>.json` inside the active configuration directory and loads starter defaults. If it was written by a **newer** Orbital version, it is left untouched and protected: Orbital runs on starter defaults without saving over it, so updating Orbital again brings everything back. Reset or Import in Settings ▸ Backup replaces it explicitly (keeping a `config.newer-version-<timestamp>.json` copy). Orbital never saves a `config.json` larger than it can load back (8 MB).

Exported backups embed every custom folder and shortcut icon they reference, so importing on another Mac restores them. Identical icons are stored once and restored as one shared file, and the size limit is derived from Orbital's own item limits, so any valid configuration can be exported.

## Usage

1. Build the release app with `./build.sh` (or test locally with `./build.sh run`).
2. Look for the monochrome Orbital ring icon in the macOS menu bar.
3. Press **`⌃⌥Space`** (or click **Open Orbital** in the menu bar) to open the radial launcher around your cursor.
4. Click an application or shortcut icon to open it, or click a folder icon to transition into that folder's rings. Or just start typing an item's name (or website domain) and press **Return**.
5. Use **arrow keys** / **Tab** to move the selection, **Return** or **Space** to open it, and right-click an icon for more actions.
6. Dismiss with **`Esc`** (the first press clears a search), pressing the shortcut again, or clicking outside the circular disc. Inside a folder, click the centre back button (or press Delete) to step up one level.
7. Choose **Manage Rings & Folders…** or **Settings…** from the menu bar to customize rings, nested folders, appearance, shortcut, backups, or opt-in Launch at Login.

## Verification & Measured Baseline

Tested on **macOS 27.2.1 (Build 26B131, Apple Silicon `arm64`)** with **MacOSX27.2.sdk** and **Apple Swift 6.4.2**:

- **Automated tests (`./build.sh test`)**: 117/117 passed covering lightweight glass masks (one 8-bit alpha bitmap per shape, correct orientation and coverage), the Finance & Markets icon set (searchable, every symbol in exactly one category), versioning (`VERSION` as the single source, oldest-reader schema writing, newer-version configs detected before decoding and protected until explicitly replaced, never saving a config too large to reload), large backups (exports over the old 24 MB cap, identical icons stored once and restored shared, missing-icon reporting, import size check before reading), network-volume shortcuts (non-blocking resolution and icons, one background check per volume, mount-table lookup), web/URL/file shortcuts (URL normalization incl. colons in paths & unsafe scheme blocking, honest add/edit failures, `~` path repair, orphaned-icon sweep, decompression-bomb image rejection, prompt favicon-fetch cancellation & time budget, flat bounded icon-cache entries, compact long-URL tooltips, suggested names/monograms, lenient decoding & validation/repair, backup icon embedding & Undo-safe icon GC, offline HTML favicon parser, icon rendering/caching, domain type-to-search, destination tooltips, right-click context menus, NSControl-free views), folder sizing (matching the main ring's size and tracks, crowded and multi-ring folders, cramped displays, widget panel stability), side widgets (lenient decoding, validation/repair, straight-edged connected silhouettes on both sides, ring-icon hit testing under the wing, row reuse across live ticks, VoiceOver press/slider actions, telemetry host-port hygiene, prewarmed tick cost, stop/release of monitoring sessions, memory-pressure purging, capped recovery backups), ring geometry & non-overlap invariants, screen clamping (including negative multi-display coordinates), folder navigation & cycle prevention, schema validation, per-value config repair & corrupt-file recovery, custom icon normalization, cleanup & backup round-trips, presentation state-machine rapid-toggle cancellation, Carbon hotkey registration/suspension/teardown/conflict rollback, shortcut safety rules, app discovery/resolution/mismatch safety (including fast missing-app resolution), bounded `IconCache`, circular hit-testing and hover resolution, centred folder-transition geometry, main-menu key equivalents, coalesced Settings saves, keyboard navigation & type-to-search ranking, magnetic targeting, Bloom entrance, context menus, lenient decoding of new style options, layout presets, Settings undo/redo, cached app discovery, keyboard-layout-aware shortcut labels, live drag-reorder previews matching what is saved, single-instance locking, and `OrbitalAppModel` persistence.
- **Bundle validation**: Confirmed `arm64`-only Mach-O, hardened-runtime signature, `MACOS` platform `minos 27.0`, `LSMinimumSystemVersion = 27.0`, `LSUIElement = true`, valid `plutil` plist, and strict `codesign --verify --deep --strict`.
- **Bundle size (`dist/Orbital.app`, release)**: **5.9 MB** (`Orbital` binary: 4.8 MB).
- **Warmed layout + radial view render latency (50 open/render/close cycles)**: **avg 0.49 ms, max 0.68 ms**.
- **Idle resource usage (live release binary, 5 s settle + 20 s idle, `vmmap --summary` / `ps` / `top`)**:
  - Physical memory footprint, widgets off: **19.9 MB**; all 8 widgets on (prewarmed): **20.8 MB**
  - Idle CPU: **0.00 s over 20 s**, **0 idle wake-ups**, 4 threads, with or without widgets (exits with status `0` on `SIGTERM`)
- **Long-run soak (12,000 off-screen open → live ticks → folder in/out → close cycles, widgets on)**: footprint flat at ~20.0 MB after a one-time ~2 MB cache warm-up; 0 mach host-port references, ports or threads gained; `leaks`: 0 leaked bytes; ~6.5 ms CPU per full cycle.

## Known Limitations

- Requires **Apple Silicon (`arm64`)** and **macOS 27.0+** (no Intel Mac, older macOS, Windows, or Linux support).
- Orbital uses public AppKit window collection behaviours (`canJoinAllSpaces`, `fullScreenAuxiliary`); macOS restricts overlays over protected system UI, the lock screen, and certain exclusive fullscreen surfaces.
- **Launch at Login** uses `SMAppService.mainApp` and may require user approval in **System Settings → General → Login Items** and a consistent app location/signature (for example, copying `Orbital.app` to `/Applications`).
- Orbital **0.1.0** cannot read a configuration that contains shortcuts: if you go back to 0.1.0, it sets that file aside as `config.corrupted-<timestamp>.json` and loads defaults (newer versions protect newer configurations instead). To return to 0.1.1+, restore that file as `config.json` or import a backup.
- File shortcuts reached through a **symlink** that points into a network share are treated as local, so they are checked directly; pick the share's own path (for example via **Browse…**) to get background checking.
- Interactive GUI checks that require live human/hardware interaction (multi-monitor hot-plug, mixed-DPI dragging, fullscreen Space switching across third-party apps, VoiceOver audio traversal, and real `NSOpenPanel` visual review) should be verified interactively on your desktop setup.

## Screenshots
<img width="1080" height="997" alt="image" src="https://github.com/user-attachments/assets/01bd673f-bced-4a62-8e50-d23e2984d7a3" />

<img width="647" height="645" alt="image" src="https://github.com/user-attachments/assets/7e8b4e0d-b455-4f72-a245-4e2b71f8b6b8" />
