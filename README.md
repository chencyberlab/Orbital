# Orbital

Lightweight, native macOS radial application launcher built with Swift, AppKit, SwiftUI, and Core Animation.

Orbital runs quietly in the menu bar (with no Dock icon or Command-Tab entry). Pressing a configurable global keyboard shortcut opens an animated circular launcher around your mouse cursor with one or more concentric rings of applications and virtual folders.

## Features

- **Menu bar utility (`LSUIElement`)**: Stays out of the Dock and Command-Tab switcher, even while Settings are open.
- **Global keyboard shortcut**: Defaults to `⌃⌥Space` (Control + Option + Space), registered via Carbon `RegisterEventHotKey` without requiring Accessibility or Input Monitoring permissions.
- **Concentric rings & pure layout engine**: Add, rename, reorder, and customize rings from inner to outer. Automatically computes non-overlapping circular geometry (accounting for hover scaling, inter-ring spacing, centre controls, and usable display bounds) with bounded auto-fitting and explicit warnings if a layout cannot fit.
- **Virtual folders**: Organize apps into nested virtual Orbital pages with their own rings, custom symbols or images, animated forward/back transitions, cycle prevention, and non-empty deletion confirmations. Deleting items or folders in Orbital never removes real applications from your Mac.
- **Smooth native animations**: GPU-composited Core Animation entrance, exit, hover, press, and folder transitions backed by an explicit presentation state machine with transition-token cancellation for rapid shortcut toggles. Respects macOS **Reduce Motion** and **Reduce Transparency** as well as in-app motion settings.
- **Native Settings & live preview**: Configure General behaviour, interactive Shortcut recording, Rings & Folders (tree sidebar, searchable application picker, `NSOpenPanel` browse, drag-and-drop, missing-app repair, and a non-launching live radial preview), Appearance, JSON Backup (export/import/reset/corrupt-file recovery), and optional user-initiated Launch at Login (`SMAppService.mainApp`).
- **Local-only & dependency-free**: Zero third-party dependencies, zero telemetry, zero network calls, zero background polling, and versioned atomic JSON configuration.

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

If `config.json` is malformed or fails schema validation, Orbital preserves the original file as `config.corrupted-<timestamp>.json` inside the active configuration directory and loads starter defaults.

## Usage

1. Build the release app with `./build.sh` (or test locally with `./build.sh run`).
2. Look for the monochrome Orbital ring icon in the macOS menu bar.
3. Press **`⌃⌥Space`** (or click **Open Orbital** in the menu bar) to open the radial launcher around your cursor.
4. Click an application icon to launch/activate it, or click a folder icon to transition into that folder's rings.
5. Dismiss with **`Esc`**, pressing the shortcut again, clicking outside the circular disc, or clicking the centre close button. Inside a folder, click the centre back button (or press Backspace) to step up one level.
6. Choose **Manage Rings & Folders…** or **Settings…** from the menu bar to customize rings, nested folders, appearance, shortcut, backups, or opt-in Launch at Login.

## Verification & Measured Baseline

Tested on **macOS 27.2.1 (Build 26B131, Apple Silicon `arm64`)** with **MacOSX27.2.sdk** and **Apple Swift 6.4.2**:

- **Automated tests (`./build.sh test`)**: 32/32 passed covering ring geometry & non-overlap invariants, screen clamping (including negative multi-display coordinates), folder navigation & cycle prevention, schema validation & corrupt-file recovery, custom icon normalization, presentation state-machine rapid-toggle cancellation, Carbon hotkey registration/suspension/teardown, app discovery/resolution/mismatch safety, bounded `IconCache`, circular hit-testing, and `OrbitalAppModel` persistence.
- **Bundle validation**: Confirmed `arm64`-only Mach-O, `MACOS` platform `minos 27.0`, `LSMinimumSystemVersion = 27.0`, `LSUIElement = true`, valid `plutil` plist, and strict `codesign --verify --deep --strict`.
- **Bundle size (`dist/Orbital.app`, release)**: **3.8 MB** (`Orbital` binary: 2.5 MB).
- **Warmed layout + radial view render latency (50 open/render/close cycles)**: **avg 0.49 ms, max 0.68 ms**.
- **Idle resource usage (live release binary, 3s settle + 2s sample via `proc_pid_rusage` / `proc_pidinfo`)**:
  - Physical memory footprint (`ri_phys_footprint`, Activity Monitor Memory): **16.94 MB**
  - Resident set size (`pti_resident_size`, including shared macOS dyld cache pages): **77.25 MB**
  - Idle CPU: **0.000%** (7 threads, exits with status `0` on `SIGTERM`)

## Known Limitations

- Requires **Apple Silicon (`arm64`)** and **macOS 27.0+** (no Intel Mac, older macOS, Windows, or Linux support).
- Orbital uses public AppKit window collection behaviours (`canJoinAllSpaces`, `fullScreenAuxiliary`); macOS restricts overlays over protected system UI, the lock screen, and certain exclusive fullscreen surfaces.
- **Launch at Login** uses `SMAppService.mainApp` and may require user approval in **System Settings → General → Login Items** and a consistent app location/signature (for example, copying `Orbital.app` to `/Applications`).
- Interactive GUI checks that require live human/hardware interaction (multi-monitor hot-plug, mixed-DPI dragging, fullscreen Space switching across third-party apps, VoiceOver audio traversal, and real `NSOpenPanel` visual review) should be verified interactively on your desktop setup.
