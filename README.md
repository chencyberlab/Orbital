# Orbital

Lightweight, native macOS radial application launcher built with Swift, AppKit, SwiftUI, and Core Animation.

Orbital runs quietly in the menu bar (with no Dock icon or Command-Tab entry). Pressing a configurable global keyboard shortcut opens an animated circular launcher around your mouse cursor with one or more concentric rings of applications and virtual folders.

## Features

- **Menu bar utility (`LSUIElement`)**: Stays out of the Dock and Command-Tab switcher, even while Settings are open. Only one copy runs per settings folder: launching Orbital again (even a different copy of the app) opens the running copy's launcher instead of starting a second instance.
- **Global keyboard shortcut**: Defaults to `⌃⌥Space` (Control + Option + Space), registered via Carbon `RegisterEventHotKey` without requiring Accessibility or Input Monitoring permissions.
- **Concentric rings & pure layout engine**: Add, rename, reorder, and customize rings from inner to outer. Automatically computes non-overlapping circular geometry (accounting for hover scaling, inter-ring spacing, centre controls, and usable display bounds) with bounded auto-fitting and explicit warnings if a layout cannot fit.
- **Virtual folders**: Organize apps into nested virtual Orbital pages with their own rings, custom symbols or images, animated forward/back transitions, cycle prevention, and non-empty deletion confirmations. Deleting items or folders in Orbital never removes real applications from your Mac.
- **Keyboard first**: Type to search the current page (best match selected, others dimmed), arrow keys to move spatially, Tab to cycle, Return to open, Delete to go back, Esc to clear or close.
- **Easy targeting**: With *Select the nearest icon* (on by default) any point on the ring highlights the closest icon, so there are no dead zones between icons. Right-click an icon for Open, Show in Finder, Hide, Quit, or Edit in Settings. Inside folders a pill on the disc shows where you are.
- **Customisable look**: Accent colour, Glass / Tinted / Solid background, Bloom or Zoom opening animation, optional ring guides and running-app dots, Compact / Balanced / Spacious presets, and a Folder Size option (*Fit Contents*, or *Match Main Ring* so folders open at the main ring's size with icons on the same rings; folders that need more room still grow), all with a live preview.
- **Optional side widgets**: Attach a live macOS status panel beside the main ring (Connected Wing joined to the ring with straight edges, or a Floating Card; Auto / Right / Left placement; Compact / Standard / Wide width), drawn with the same subtle rim as the ring. Choose up to 8 widgets from Battery, System (CPU & RAM), Storage, Network Speed, CPU & Load, Memory, interactive Sound (mute toggle, live volume scrubbing, VoiceOver slider), Clock & Date, System Status (uptime, thermal state, running apps), and a Quick Bar (Displays, Mute, Network, Bluetooth, Widget Settings). Off by default and requires zero macOS permissions. Telemetry is sampled only while the launcher (or the Settings preview) is visible; slow reads (disk capacity, CoreAudio start-up) are prewarmed off the main thread so a full live tick costs ~3–4 ms.
- **Smooth native animations**: GPU-composited Core Animation entrance, exit, hover, press, and folder transitions backed by an explicit presentation state machine with transition-token cancellation for rapid shortcut toggles. Respects macOS **Reduce Motion** and **Reduce Transparency** as well as in-app motion settings.
- **Native Settings & live preview**: Configure General behaviour, interactive Shortcut recording, Rings & Folders (tree sidebar, multi-select application picker, `NSOpenPanel` browse, drag-and-drop, missing-app repair, and a non-launching live radial preview), Appearance, JSON Backup (export/import with embedded custom folder icons, reset, corrupt-file recovery), and optional user-initiated Launch at Login (`SMAppService.mainApp`). Every Settings edit supports Undo / Redo (including Reset and Import) until the Settings window closes.
- **Local-only & dependency-free**: Zero third-party dependencies, zero telemetry, zero network calls, zero background polling, and versioned atomic JSON configuration.
- **Bounded resource use for long-running sessions**: Caches are size-limited and released when macOS reports memory pressure (icon, widget symbol and mask caches, the Settings picker cache, and a closed Settings window); the Settings window frees its UI when closed; automatic recovery copies of `config.json` are capped at the newest 5 per kind.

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

If `config.json` contains individually invalid values (for example an out-of-range slider value, an empty name, or an unusable shortcut), Orbital repairs just those values, keeps the original as `config.before-repair-<timestamp>.json`, and lists what it changed. If the file is unreadable, structurally invalid, or was written by a newer Orbital version, Orbital preserves it as `config.corrupted-<timestamp>.json` inside the active configuration directory and loads starter defaults.

Exported backups embed any custom folder icons they reference, so importing on another Mac restores them.

## Usage

1. Build the release app with `./build.sh` (or test locally with `./build.sh run`).
2. Look for the monochrome Orbital ring icon in the macOS menu bar.
3. Press **`⌃⌥Space`** (or click **Open Orbital** in the menu bar) to open the radial launcher around your cursor.
4. Click an application icon to launch/activate it, or click a folder icon to transition into that folder's rings. Or just start typing an app's name and press **Return**.
5. Use **arrow keys** / **Tab** to move the selection, **Return** or **Space** to open it, and right-click an icon for more actions.
6. Dismiss with **`Esc`** (the first press clears a search), pressing the shortcut again, or clicking outside the circular disc. Inside a folder, click the centre back button (or press Delete) to step up one level.
7. Choose **Manage Rings & Folders…** or **Settings…** from the menu bar to customize rings, nested folders, appearance, shortcut, backups, or opt-in Launch at Login.

## Verification & Measured Baseline

Tested on **macOS 27.2.1 (Build 26B131, Apple Silicon `arm64`)** with **MacOSX27.2.sdk** and **Apple Swift 6.4.2**:

- **Automated tests (`./build.sh test`)**: 88/88 passed covering folder sizing (matching the main ring's size and tracks, crowded and multi-ring folders, cramped displays, widget panel stability), side widgets (lenient decoding, validation/repair, straight-edged connected silhouettes on both sides, ring-icon hit testing under the wing, row reuse across live ticks, VoiceOver press/slider actions, telemetry host-port hygiene, prewarmed tick cost, stop/release of monitoring sessions, memory-pressure purging, capped recovery backups), ring geometry & non-overlap invariants, screen clamping (including negative multi-display coordinates), folder navigation & cycle prevention, schema validation, per-value config repair & corrupt-file recovery, custom icon normalization, cleanup & backup round-trips, presentation state-machine rapid-toggle cancellation, Carbon hotkey registration/suspension/teardown/conflict rollback, shortcut safety rules, app discovery/resolution/mismatch safety (including fast missing-app resolution), bounded `IconCache`, circular hit-testing and hover resolution, centred folder-transition geometry, main-menu key equivalents, coalesced Settings saves, keyboard navigation & type-to-search ranking, magnetic targeting, Bloom entrance, context menus, lenient decoding of new style options, layout presets, Settings undo/redo, cached app discovery, keyboard-layout-aware shortcut labels, live drag-reorder previews matching what is saved, single-instance locking, and `OrbitalAppModel` persistence.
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
- Interactive GUI checks that require live human/hardware interaction (multi-monitor hot-plug, mixed-DPI dragging, fullscreen Space switching across third-party apps, VoiceOver audio traversal, and real `NSOpenPanel` visual review) should be verified interactively on your desktop setup.

## Screenshots
<img width="1080" height="997" alt="image" src="https://github.com/user-attachments/assets/01bd673f-bced-4a62-8e50-d23e2984d7a3" />

<img width="647" height="645" alt="image" src="https://github.com/user-attachments/assets/7e8b4e0d-b455-4f72-a245-4e2b71f8b6b8" />
