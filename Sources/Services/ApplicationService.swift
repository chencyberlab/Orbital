import AppKit
import Foundation
import UniformTypeIdentifiers

public struct DiscoveredApplication: Identifiable, Equatable, Hashable, Sendable {
    public var id: String { path }
    public let name: String
    public let bundleIdentifier: String?
    public let path: String

    public func toReference() -> ApplicationReference {
        ApplicationReference(name: name, bundleIdentifier: bundleIdentifier, path: path)
    }
}

public struct RunningApplicationsSnapshot: Equatable, Sendable {
    public let bundleIdentifiers: Set<String>
    public let bundlePaths: Set<String>

    public init(bundleIdentifiers: Set<String>, bundlePaths: Set<String>) {
        self.bundleIdentifiers = bundleIdentifiers
        self.bundlePaths = bundlePaths
    }

    public func isRunning(_ reference: ApplicationReference, resolvedURL: URL? = nil) -> Bool {
        if let bundleID = reference.bundleIdentifier, !bundleID.isEmpty, bundleIdentifiers.contains(bundleID) {
            return true
        }
        let savedPath = URL(fileURLWithPath: reference.path).standardizedFileURL.path
        if bundlePaths.contains(savedPath) {
            return true
        }
        if let resolvedPath = resolvedURL?.standardizedFileURL.path, bundlePaths.contains(resolvedPath) {
            return true
        }
        return false
    }
}

public enum ApplicationResolution: Equatable, Sendable {
    case available(url: URL)
    case moved(url: URL, originalPath: String)
    case missing(reason: String)

    public var resolvedURL: URL? {
        switch self {
        case .available(let url), .moved(let url, _):
            return url
        case .missing:
            return nil
        }
    }

    public var isAvailable: Bool {
        resolvedURL != nil
    }
}

public enum ApplicationLaunchError: Error, LocalizedError, Equatable, Sendable {
    case applicationMissing(name: String, reason: String)
    case launchFailed(name: String, reason: String)

    public var errorDescription: String? {
        switch self {
        case .applicationMissing(let name, let reason):
            return "Could not find '\(name)': \(reason)"
        case .launchFailed(let name, let reason):
            return "Failed to open '\(name)': \(reason)"
        }
    }
}

/// Discovers, resolves, and launches native macOS applications via Bundle, FileManager, and NSWorkspace.
/// Never shells out or traverses internal `.app` bundle contents.
public final class ApplicationService: @unchecked Sendable {
    private let fileManager: FileManager
    private let searchRoots: [URL]

    public init(fileManager: FileManager = .default, searchRoots: [URL]? = nil) {
        self.fileManager = fileManager
        if let searchRoots {
            self.searchRoots = searchRoots
        } else {
            let userApps = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
                .appendingPathComponent("Applications", isDirectory: true)
            self.searchRoots = [
                URL(fileURLWithPath: "/Applications", isDirectory: true),
                URL(fileURLWithPath: "/System/Applications", isDirectory: true),
                userApps
            ]
        }
    }

    /// Scans standard application directories (including subdirectories like Utilities) off the main actor.
    /// Does not traverse inside `.app` bundles and deduplicates results cleanly.
    public func discoverApplications() async -> [DiscoveredApplication] {
        let roots = self.searchRoots
        return await Task.detached(priority: .userInitiated) {
            Self.scanRoots(roots)
        }.value
    }

    public static func scanRoots(_ roots: [URL], maxSubdirectoryDepth: Int = 2) -> [DiscoveredApplication] {
        let fm = FileManager.default
        var seenPaths = Set<String>()
        var seenBundleIDs = Set<String>()
        var results: [DiscoveredApplication] = []

        func scanDirectory(_ dir: URL, depth: Int) {
            guard depth <= maxSubdirectoryDepth else { return }
            guard let entries = try? fm.contentsOfDirectory(
                at: dir,
                includingPropertiesForKeys: [.isDirectoryKey, .isPackageKey],
                options: [.skipsHiddenFiles]
            ) else {
                return
            }

            for entry in entries {
                let ext = entry.pathExtension.lowercased()
                if ext == "app" {
                    let standardized = entry.standardizedFileURL.path
                    guard seenPaths.insert(standardized).inserted else { continue }
                    if let app = inspectApplication(at: entry, fileManager: fm) {
                        if let bid = app.bundleIdentifier {
                            // Deduplicate identical bundle IDs while preferring primary /Applications & /System/Applications order.
                            guard seenBundleIDs.insert(bid).inserted else { continue }
                        }
                        results.append(app)
                    }
                    // Never descend inside an .app bundle!
                    continue
                }

                // Recurse shallowly into normal folders (e.g. /System/Applications/Utilities), skipping packages.
                let values = try? entry.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])
                if values?.isDirectory == true && values?.isPackage != true {
                    scanDirectory(entry, depth: depth + 1)
                }
            }
        }

        for root in roots where fm.fileExists(atPath: root.path) {
            scanDirectory(root, depth: 0)
        }

        return results.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    public static func inspectApplication(at url: URL, fileManager: FileManager = .default) -> DiscoveredApplication? {
        let stdURL = url.standardizedFileURL
        guard fileManager.fileExists(atPath: stdURL.path) else { return nil }
        guard stdURL.pathExtension.lowercased() == "app" else { return nil }

        let bundle = Bundle(url: stdURL)
        let bundleID = bundle?.bundleIdentifier
        let displayName =
            (bundle?.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty
            ?? (bundle?.object(forInfoDictionaryKey: "CFBundleName") as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty
            ?? fileManager.displayName(atPath: stdURL.path).replacingOccurrences(of: ".app", with: "")

        return DiscoveredApplication(
            name: displayName,
            bundleIdentifier: bundleID,
            path: stdURL.path
        )
    }

    /// Captures a point-in-time snapshot of currently running macOS applications via NSWorkspace (no background polling).
    @MainActor
    public func runningApplicationsSnapshot() -> RunningApplicationsSnapshot {
        var ids = Set<String>()
        var paths = Set<String>()
        for app in NSWorkspace.shared.runningApplications where !app.isTerminated {
            if let bid = app.bundleIdentifier, !bid.isEmpty {
                ids.insert(bid)
            }
            if let path = app.bundleURL?.standardizedFileURL.path {
                paths.insert(path)
            }
        }
        return RunningApplicationsSnapshot(bundleIdentifiers: ids, bundlePaths: paths)
    }

    /// Resolves a stored ApplicationReference:
    /// 1. Prefer the saved path if it exists AND its bundle identifier matches (when a bundle ID was recorded).
    /// 2. Otherwise fall back to resolving by bundle identifier via NSWorkspace (and standard app search roots) to detect moved apps.
    /// 3. Never silently resolve to a mismatched application.
    public func resolve(_ reference: ApplicationReference) -> ApplicationResolution {
        let savedURL = URL(fileURLWithPath: reference.path).standardizedFileURL
        let savedExists = fileManager.fileExists(atPath: savedURL.path)

        if savedExists && savedURL.pathExtension.lowercased() == "app" {
            if let expectedID = reference.bundleIdentifier, !expectedID.isEmpty {
                let foundID = Bundle(url: savedURL)?.bundleIdentifier
                if foundID == expectedID {
                    return .available(url: savedURL)
                }
                // Saved path now points to a DIFFERENT bundle! Do not launch mismatched app; try resolving by bundle ID.
                if let relocated = resolveURL(forBundleIdentifier: expectedID) {
                    return .moved(url: relocated.standardizedFileURL, originalPath: reference.path)
                }
                return .missing(reason: "The application at '\(reference.path)' no longer matches bundle identifier '\(expectedID)'.")
            }
            return .available(url: savedURL)
        }

        if let expectedID = reference.bundleIdentifier, !expectedID.isEmpty,
           let relocated = resolveURL(forBundleIdentifier: expectedID) {
            return .moved(url: relocated.standardizedFileURL, originalPath: reference.path)
        }

        return .missing(reason: "Application could not be found at '\(reference.path)'.")
    }

    /// Resolves a bundle identifier through LaunchServices only.
    ///
    /// LaunchServices already indexes `/Applications`, `/System/Applications`, and `~/Applications`, so a
    /// filesystem scan fallback would almost never find anything it missed — yet it cost tens of milliseconds
    /// per uninstalled app, synchronously on the main thread, every time the launcher or Settings rendered.
    private func resolveURL(forBundleIdentifier bundleID: String) -> URL? {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID),
              fileManager.fileExists(atPath: url.path) else {
            return nil
        }
        // Never resolve to a bundle that claims a different identifier.
        if let foundID = Bundle(url: url)?.bundleIdentifier, foundID != bundleID {
            return nil
        }
        return url
    }

    /// Opens or activates a resolved macOS application using NSWorkspace.
    @MainActor
    public func launch(
        _ reference: ApplicationReference,
        completion: @escaping @MainActor (Result<URL, ApplicationLaunchError>) -> Void
    ) {
        let resolution = resolve(reference)
        guard let url = resolution.resolvedURL else {
            if case .missing(let reason) = resolution {
                completion(.failure(.applicationMissing(name: reference.name, reason: reason)))
            } else {
                completion(.failure(.applicationMissing(name: reference.name, reason: "Unavailable application.")))
            }
            return
        }

        let openConfig = NSWorkspace.OpenConfiguration()
        openConfig.activates = true
        openConfig.addsToRecentItems = false

        NSWorkspace.shared.openApplication(at: url, configuration: openConfig) { _, error in
            Task { @MainActor in
                if let error {
                    completion(.failure(.launchFailed(name: reference.name, reason: error.localizedDescription)))
                } else {
                    completion(.success(url))
                }
            }
        }
    }

    /// Presents a native NSOpenPanel to select an application from any location.
    @MainActor
    public func chooseApplicationViaPanel(parentWindow: NSWindow? = nil) -> DiscoveredApplication? {
        let panel = NSOpenPanel()
        panel.title = "Choose Application"
        panel.prompt = "Select"
        panel.allowsMultipleSelection = false
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.treatsFilePackagesAsDirectories = false
        panel.allowedContentTypes = [.applicationBundle]
        panel.directoryURL = URL(fileURLWithPath: "/Applications", isDirectory: true)

        let response: NSApplication.ModalResponse
        if let parentWindow {
            // Keep synchronous convenience for sheet-less modal in accessory app without losing panel focus
            NSApp.activate()
            parentWindow.makeKeyAndOrderFront(nil)
            response = panel.runModal()
        } else {
            NSApp.activate()
            response = panel.runModal()
        }

        guard response == .OK, let url = panel.url else { return nil }
        return Self.inspectApplication(at: url, fileManager: fileManager)
    }
}

private extension String {
    var nonEmpty: String? {
        isEmpty ? nil : self
    }
}
