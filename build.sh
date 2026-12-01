#!/bin/bash
set -euo pipefail

# Orbital build, test, run, and clean script.
# Builds directly with swiftc and assembles dist/Orbital.app manually.
# All project-controlled intermediates, caches, logs, and test outputs stay under .build/ and dist/.

MIN_MACOS_MAJOR=27
MIN_MACOS_VERSION="27.0"
APP_NAME="Orbital"
TARGET_TRIPLE="arm64-apple-macos${MIN_MACOS_VERSION}"

die() {
    printf 'error: %s\n' "$*" >&2
    exit 1
}

info() {
    printf '==> %s\n' "$*"
}

resolve_root() {
    local script_dir
    script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
    [ -n "$script_dir" ] || die "Could not determine repository root."
    [ "$script_dir" != "/" ] || die "Refusing to operate on filesystem root."
    [ -f "$script_dir/build.sh" ] || die "Repository root validation failed: build.sh not found in $script_dir"
    [ -f "$script_dir/Resources/Info.plist" ] || die "Repository root validation failed: Resources/Info.plist not found in $script_dir"
    printf '%s' "$script_dir"
}

ROOT="$(resolve_root)"
cd "$ROOT"

BUILD="$ROOT/.build"
DIST="$ROOT/dist"
VERSION_FILE="$ROOT/VERSION"

# Ensure a path is strictly inside $ROOT and none of its existing path components are symlinks.
assert_safe_repo_path() {
    local target="$1"
    case "$target" in
        "$ROOT/"*) ;;
        *)
            die "Refusing unsafe path outside repository root: $target"
            ;;
    esac

    local rel="${target#"$ROOT/"}"
    [ -n "$rel" ] || die "Refusing repository root as target path."

    local cur="$ROOT"
    local rest="$rel"
    local part=""
    while [ -n "$rest" ]; do
        case "$rest" in
            */*)
                part="${rest%%/*}"
                rest="${rest#*/}"
                ;;
            *)
                part="$rest"
                rest=""
                ;;
        esac
        [ -n "$part" ] || continue
        if [ "$part" = "." ] || [ "$part" = ".." ]; then
            die "Refusing non-canonical path component '$part' in: $target"
        fi
        cur="$cur/$part"
        if [ -L "$cur" ]; then
            die "Refusing symlinked build/output path: $cur"
        fi
    done

    if [ -d "$target" ]; then
        local resolved
        resolved="$(cd "$target" && pwd -P)"
        case "$resolved" in
            "$ROOT/"*) ;;
            *)
                die "Refusing path that resolves outside repository root: $target -> $resolved"
                ;;
        esac
    fi
}

# Validate that no symlink inside an existing managed directory points outside the repository.
assert_no_escaping_symlinks_inside() {
    local dir="$1"
    [ -d "$dir" ] || return 0
    local link
    while IFS= read -r -d '' link; do
        local raw_target
        raw_target="$(readlink "$link")"
        if [ -z "$raw_target" ]; then
            die "Refusing unreadable symlink inside managed directory: $link"
        fi
        case "$raw_target" in
            /*|..|../*|*/..|*/../*)
                die "Refusing potentially escaping symlink inside managed directory: $link -> $raw_target"
                ;;
        esac
        if [ -e "$link" ]; then
            local resolved_target=""
            if [ -d "$link" ]; then
                resolved_target="$(cd "$link" && pwd -P)"
            else
                local parent_dir
                parent_dir="$(dirname "$link")"
                resolved_target="$(cd "$parent_dir" && cd "$(dirname "$raw_target")" 2>/dev/null && pwd -P || true)"
            fi
            case "$resolved_target" in
                "$ROOT/"*) ;;
                *)
                    die "Refusing symlink escaping repository root: $link -> $raw_target"
                    ;;
            esac
        fi
    done < <(find "$dir" -type l -print0 2>/dev/null || true)
}

prepare_directories() {
    local subdirs=(
        "$BUILD"
        "$BUILD/tmp"
        "$BUILD/cache"
        "$BUILD/cache/clang"
        "$BUILD/cache/swift"
        "$BUILD/home"
        "$BUILD/modules"
        "$BUILD/objects"
        "$BUILD/intermediates"
        "$BUILD/logs"
        "$BUILD/tests"
        "$BUILD/tests/runtime"
        "$BUILD/tests/tmp"
        "$BUILD/generated"
        "$BUILD/runtime"
        "$DIST"
    )
    local d
    for d in "${subdirs[@]}"; do
        assert_safe_repo_path "$d"
    done
    for d in "${subdirs[@]}"; do
        mkdir -p "$d"
    done
}

# Export build-isolation environment variables for toolchain subprocesses.
# Do NOT invoke the built Orbital app itself with a fake HOME.
configure_toolchain_env() {
    export TMPDIR="$BUILD/tmp/"
    export TMP="$TMPDIR"
    export TEMP="$TMPDIR"
    export CLANG_MODULE_CACHE_PATH="$BUILD/cache/clang"
    export SWIFT_MODULE_CACHE_PATH="$BUILD/cache/swift"
    export XDG_CACHE_HOME="$BUILD/cache"
    export XDG_CONFIG_HOME="$BUILD/home/.config"
    export XDG_DATA_HOME="$BUILD/home/.local/share"
    export MACOSX_DEPLOYMENT_TARGET="$MIN_MACOS_VERSION"
}

resolve_toolchain() {
    command -v xcrun >/dev/null 2>&1 || die "xcrun not found. Install Apple Xcode or Command Line Tools supporting macOS ${MIN_MACOS_VERSION}+."

    SDK_PATH="$(HOME="$BUILD/home" xcrun --sdk macosx --show-sdk-path 2>/dev/null)" || die "Could not locate macOS SDK via xcrun."
    SDK_VERSION="$(HOME="$BUILD/home" xcrun --sdk macosx --show-sdk-version 2>/dev/null)" || die "Could not determine macOS SDK version via xcrun."
    SWIFTC="$(HOME="$BUILD/home" xcrun --sdk macosx --find swiftc 2>/dev/null)" || die "Could not locate swiftc via xcrun."

    [ -d "$SDK_PATH" ] || die "Resolved macOS SDK path does not exist: $SDK_PATH"
    [ -x "$SWIFTC" ] || die "Resolved swiftc is not executable: $SWIFTC"

    local sdk_major="${SDK_VERSION%%.*}"
    case "$sdk_major" in
        ''|*[!0-9]*)
            die "Unrecognized macOS SDK version: $SDK_VERSION"
            ;;
    esac
    if [ "$sdk_major" -lt "$MIN_MACOS_MAJOR" ]; then
        die "macOS SDK ${SDK_VERSION} is too old. Orbital requires an SDK supporting macOS ${MIN_MACOS_VERSION}+ (found ${SDK_PATH})."
    fi
}

# The repository-root VERSION file is the single source of the app version: it is stamped into Info.plist
# (CFBundleShortVersionString / CFBundleVersion) and compiled into the app as `OrbitalVersion.current`.
read_version() {
    [ -f "$VERSION_FILE" ] || die "VERSION file not found at $VERSION_FILE"
    APP_VERSION="$(tr -d '[:space:]' < "$VERSION_FILE")"
    if ! printf '%s' "$APP_VERSION" | grep -Eq '^[0-9]+\.[0-9]+\.[0-9]+$'; then
        die "VERSION must be MAJOR.MINOR.PATCH (for example 0.1.1), got '$APP_VERSION'"
    fi
}

generate_version_source() {
    GENERATED_VERSION_SOURCE="$BUILD/generated/OrbitalVersion.swift"
    assert_safe_repo_path "$GENERATED_VERSION_SOURCE"
    cat > "$GENERATED_VERSION_SOURCE" <<SWIFT
// Generated by build.sh from VERSION. Do not edit; change VERSION instead.
public enum OrbitalVersion {
    public static let current = "$APP_VERSION"
}
SWIFT
}

stamp_version_into_plist() {
    local plist="$1"
    local key
    for key in CFBundleShortVersionString CFBundleVersion; do
        /usr/libexec/PlistBuddy -c "Delete :$key" "$plist" >/dev/null 2>&1 || true
        /usr/libexec/PlistBuddy -c "Add :$key string $APP_VERSION" "$plist" >/dev/null \
            || die "Could not write $key to $plist"
    done
}

collect_swift_files() {
    local search_dir="$1"
    local exclude_path="${2:-}"
    COLLECTED_FILES=()
    [ -d "$search_dir" ] || return 0

    local f
    while IFS= read -r -d '' f; do
        if [ -n "$exclude_path" ] && [ "$f" = "$exclude_path" ]; then
            continue
        fi
        COLLECTED_FILES+=("$f")
    done < <(find "$search_dir" -type f -name '*.swift' -print0 | LC_ALL=C sort -z)
}

validate_binary() {
    local bin_path="$1"
    [ -x "$bin_path" ] || die "Expected executable missing: $bin_path"

    local archs
    archs="$(lipo -archs "$bin_path")"
    if [ "$archs" != "arm64" ]; then
        die "Architecture validation failed for $bin_path: expected 'arm64', got '$archs'"
    fi

    local build_info
    build_info="$(vtool -show-build "$bin_path")"
    if ! printf '%s\n' "$build_info" | grep -q "platform MACOS"; then
        die "Platform validation failed for $bin_path: MACOS platform not found."
    fi
    if ! printf '%s\n' "$build_info" | grep -Eq "minos[[:space:]]+${MIN_MACOS_VERSION}(\.0)?$"; then
        die "Deployment target validation failed for $bin_path: expected minos ${MIN_MACOS_VERSION}, got:\n$build_info"
    fi
}

validate_bundle() {
    local bundle_path="$1"
    local plist_path="$bundle_path/Contents/Info.plist"
    local exec_path="$bundle_path/Contents/MacOS/$APP_NAME"

    [ -f "$plist_path" ] || die "Bundle Info.plist missing: $plist_path"
    plutil -lint "$plist_path" >/dev/null || die "Info.plist failed plutil validation."

    local min_sys ui_element exec_name bundle_name short_version bundle_version
    min_sys="$(/usr/libexec/PlistBuddy -c 'Print :LSMinimumSystemVersion' "$plist_path")"
    ui_element="$(/usr/libexec/PlistBuddy -c 'Print :LSUIElement' "$plist_path")"
    exec_name="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "$plist_path")"
    bundle_name="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleName' "$plist_path")"

    [ "$min_sys" = "$MIN_MACOS_VERSION" ] || die "Info.plist LSMinimumSystemVersion must be ${MIN_MACOS_VERSION} (got '$min_sys')."
    [ "$ui_element" = "true" ] || die "Info.plist LSUIElement must be true (got '$ui_element')."
    [ "$exec_name" = "$APP_NAME" ] || die "Info.plist CFBundleExecutable must be ${APP_NAME} (got '$exec_name')."
    [ "$bundle_name" = "$APP_NAME" ] || die "Info.plist CFBundleName must be ${APP_NAME} (got '$bundle_name')."
    short_version="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$plist_path")"
    bundle_version="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$plist_path")"
    [ "$short_version" = "$APP_VERSION" ] || die "Info.plist CFBundleShortVersionString must match VERSION ${APP_VERSION} (got '$short_version')."
    [ "$bundle_version" = "$APP_VERSION" ] || die "Info.plist CFBundleVersion must match VERSION ${APP_VERSION} (got '$bundle_version')."

    validate_binary "$exec_path"

    HOME="$BUILD/home" codesign --verify --deep --strict "$bundle_path" || die "Code signature verification failed for $bundle_path"
}

build_app() {
    local mode="${1:-release}"
    prepare_directories
    configure_toolchain_env
    resolve_toolchain

    read_version
    generate_version_source

    collect_swift_files "$ROOT/Sources"
    if [ "${#COLLECTED_FILES[@]}" -eq 0 ]; then
        die "No Swift source files found under $ROOT/Sources"
    fi
    COLLECTED_FILES+=("$GENERATED_VERSION_SOURCE")

    local staging_root="$BUILD/intermediates/staging"
    local staging_app="$staging_root/${APP_NAME}.app"
    local staging_contents="$staging_app/Contents"
    local staging_macos="$staging_contents/MacOS"
    local staging_resources="$staging_contents/Resources"
    local staging_exec="$staging_macos/$APP_NAME"
    local compile_log="$BUILD/logs/build-${mode}.log"

    assert_safe_repo_path "$staging_root"
    rm -rf "$staging_root"
    mkdir -p "$staging_macos" "$staging_resources"

    local opt_flags=()
    if [ "$mode" = "debug" ]; then
        opt_flags=(-Onone -g -DDEBUG)
    elif [ "$mode" = "release" ]; then
        opt_flags=(-O -whole-module-optimization)
    else
        die "Unknown build mode: $mode"
    fi

    info "Compiling ${APP_NAME} ${APP_VERSION} (${mode}, ${TARGET_TRIPLE}, SDK ${SDK_VERSION})..."
    local swift_cmd=(
        "$SWIFTC"
        -target "$TARGET_TRIPLE"
        -sdk "$SDK_PATH"
        -module-name "$APP_NAME"
        -module-cache-path "$BUILD/cache/swift"
        -Xcc "-fmodules-cache-path=$BUILD/cache/clang"
        "${opt_flags[@]}"
        -framework AppKit
        -framework SwiftUI
        -framework Carbon
        -framework ServiceManagement
        -framework QuartzCore
        -framework UniformTypeIdentifiers
        -framework IOKit
        -framework CoreAudio
        -framework AudioToolbox
        -framework SystemConfiguration
        "${COLLECTED_FILES[@]}"
        -o "$staging_exec"
    )

    if ! HOME="$BUILD/home" "${swift_cmd[@]}" >"$compile_log" 2>&1; then
        cat "$compile_log" >&2
        die "Compilation failed (see $compile_log)."
    fi
    if [ -s "$compile_log" ]; then
        cat "$compile_log"
    fi

    if [ "$mode" = "debug" ]; then
        local dsym_out="$BUILD/intermediates/${APP_NAME}.dSYM"
        assert_safe_repo_path "$dsym_out"
        rm -rf "$dsym_out"
        if [ -d "${staging_exec}.dSYM" ]; then
            mv "${staging_exec}.dSYM" "$dsym_out"
        elif command -v dsymutil >/dev/null 2>&1; then
            HOME="$BUILD/home" dsymutil "$staging_exec" -o "$dsym_out" >/dev/null 2>&1 || true
        fi
    else
        rm -rf "${staging_exec}.dSYM"
    fi

    cp -X "$ROOT/Resources/Info.plist" "$staging_contents/Info.plist"
    stamp_version_into_plist "$staging_contents/Info.plist"
    printf 'APPL????' > "$staging_contents/PkgInfo"

    if [ -f "$ROOT/Resources/AppIcon.icns" ]; then
        cp -X "$ROOT/Resources/AppIcon.icns" "$staging_resources/AppIcon.icns"
    fi
    if [ -d "$ROOT/Resources/Assets" ]; then
        cp -XR "$ROOT/Resources/Assets" "$staging_resources/Assets"
    fi

    # Strip any stray extended attributes (e.g. quarantine/provenance) before signing.
    xattr -cr "$staging_app" 2>/dev/null || true

    local sign_identity="${ORBITAL_CODESIGN_IDENTITY:--}"
    info "Signing ${APP_NAME}.app (identity: ${sign_identity})..."
    # Hardened runtime is required for notarization and harmless for local ad-hoc builds.
    HOME="$BUILD/home" codesign --force --deep --options runtime --sign "$sign_identity" "$staging_app"

    info "Validating bundle, architecture, deployment target, and signature..."
    validate_bundle "$staging_app"

    local final_app="$DIST/${APP_NAME}.app"
    local backup_root="$BUILD/intermediates/previous"
    assert_safe_repo_path "$final_app"
    assert_safe_repo_path "$backup_root"
    rm -rf "$backup_root"
    mkdir -p "$backup_root"

    if [ -e "$final_app" ]; then
        mv "$final_app" "$backup_root/${APP_NAME}.app"
    fi
    mv "$staging_app" "$final_app"
    rm -rf "$backup_root" "$staging_root"

    info "Built $final_app ${APP_VERSION} (${mode})"
}

run_tests() {
    prepare_directories
    configure_toolchain_env
    resolve_toolchain

    read_version
    generate_version_source

    collect_swift_files "$ROOT/Sources" "$ROOT/Sources/main.swift"
    local app_sources=("${COLLECTED_FILES[@]}" "$GENERATED_VERSION_SOURCE")
    collect_swift_files "$ROOT/Tests"
    local test_sources=("${COLLECTED_FILES[@]}")

    if [ "${#test_sources[@]}" -eq 0 ]; then
        die "No Swift test files found under $ROOT/Tests"
    fi

    local test_bin="$BUILD/tests/OrbitalTests"
    local test_log="$BUILD/logs/test-build.log"
    local test_runtime="$BUILD/tests/runtime"
    local test_tmp="$BUILD/tests/tmp"

    assert_safe_repo_path "$test_bin"
    assert_safe_repo_path "$test_runtime"
    assert_safe_repo_path "$test_tmp"
    rm -rf "$test_runtime" "$test_tmp"
    mkdir -p "$test_runtime" "$test_tmp"

    info "Compiling test suite (${TARGET_TRIPLE}, SDK ${SDK_VERSION})..."
    local swift_cmd=(
        "$SWIFTC"
        -target "$TARGET_TRIPLE"
        -sdk "$SDK_PATH"
        -module-name "OrbitalTests"
        -module-cache-path "$BUILD/cache/swift"
        -Xcc "-fmodules-cache-path=$BUILD/cache/clang"
        -Onone -g -DDEBUG -DTESTING
        -framework AppKit
        -framework SwiftUI
        -framework Carbon
        -framework ServiceManagement
        -framework QuartzCore
        -framework UniformTypeIdentifiers
        -framework IOKit
        -framework CoreAudio
        -framework AudioToolbox
        -framework SystemConfiguration
        "${app_sources[@]}"
        "${test_sources[@]}"
        -o "$test_bin"
    )

    if ! HOME="$BUILD/home" "${swift_cmd[@]}" >"$test_log" 2>&1; then
        cat "$test_log" >&2
        die "Test compilation failed (see $test_log)."
    fi
    if [ -s "$test_log" ]; then
        cat "$test_log"
    fi

    validate_binary "$test_bin"

    info "Running Orbital test suite (repo-local config: $test_runtime)..."
    ORBITAL_CONFIG_DIR="$test_runtime" ORBITAL_TEST_TMPDIR="$test_tmp" ORBITAL_VERSION_FILE="$VERSION_FILE" "$test_bin"
}

run_app() {
    build_app debug

    if pgrep -x "$APP_NAME" >/dev/null 2>&1; then
        die "An instance of ${APP_NAME} is already running. Quit the running instance first so development runs do not collide with it."
    fi

    local runtime_dir="$BUILD/runtime"
    assert_safe_repo_path "$runtime_dir"
    mkdir -p "$runtime_dir"

    local app_exec="$DIST/${APP_NAME}.app/Contents/MacOS/$APP_NAME"
    [ -x "$app_exec" ] || die "Built executable not found: $app_exec"

    info "Launching ${APP_NAME} with repo-local configuration ($runtime_dir)..."
    # Preserve the user's real HOME for normal macOS app runtime; pass repo-local config explicitly.
    ORBITAL_CONFIG_DIR="$runtime_dir" "$app_exec" --config-dir "$runtime_dir"
}

clean_repo() {
    assert_safe_repo_path "$BUILD"
    assert_safe_repo_path "$DIST"
    assert_no_escaping_symlinks_inside "$BUILD"
    assert_no_escaping_symlinks_inside "$DIST"

    info "Removing repo-local generated directories (.build/ and dist/)..."
    rm -rf "$BUILD" "$DIST"
    info "Clean complete. Sources, Resources, and user configuration in ~/Library/Application Support/Orbital/ were preserved."
}

usage() {
    cat <<EOF
Usage: ./build.sh [command]

The app version comes from the VERSION file in the repository root (MAJOR.MINOR.PATCH).

Commands:
  (none) | release   Build optimized dist/${APP_NAME}.app (arm64, macOS ${MIN_MACOS_VERSION}+)
  debug              Build debug dist/${APP_NAME}.app with symbols in .build/intermediates/
  run                Build debug app and run with repo-local config (.build/runtime/)
  test               Compile and execute unit/integration tests using repo-local state
  clean              Remove .build/ and dist/ (including repo-local dev config in .build/runtime/)
  help               Show this help message
EOF
}

cmd="${1:-release}"
case "$cmd" in
    release)
        build_app release
        ;;
    debug)
        build_app debug
        ;;
    run)
        run_app
        ;;
    test)
        run_tests
        ;;
    clean)
        clean_repo
        ;;
    -h|--help|help)
        usage
        ;;
    *)
        die "Unknown command '$cmd'. Run './build.sh help' for usage."
        ;;
esac
