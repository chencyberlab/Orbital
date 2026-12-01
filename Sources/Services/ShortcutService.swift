import AppKit
import Foundation

public enum ShortcutResolution: Equatable, Sendable {
    case availableURL(URL)
    case availableFile(URL, isDirectory: Bool)
    case missing(reason: String)

    public var resolvedURL: URL? {
        switch self {
        case .availableURL(let url), .availableFile(let url, _):
            return url
        case .missing:
            return nil
        }
    }

    public var isAvailable: Bool {
        resolvedURL != nil
    }
}

public enum ShortcutLaunchError: Error, LocalizedError, Equatable, Sendable {
    case targetMissing(name: String, reason: String)
    case launchFailed(name: String, reason: String)

    public var errorDescription: String? {
        switch self {
        case .targetMissing(let name, let reason):
            return "Could not find ‘\(name)’: \(reason)"
        case .launchFailed(let name, let reason):
            return "Failed to open ‘\(name)’: \(reason)"
        }
    }
}

public enum FaviconFetchError: Error, LocalizedError, Equatable, Sendable {
    case unsupportedURL
    case networkFailed(String)
    case iconNotFound

    public var errorDescription: String? {
        switch self {
        case .unsupportedURL:
            return "Site icons can only be fetched for http:// or https:// website URLs."
        case .networkFailed(let detail):
            return "Could not reach the site (\(detail))."
        case .iconNotFound:
            return "No supported icon was found for this website. You can pick an SF Symbol or choose a custom image instead."
        }
    }
}

/// Validates, normalizes, resolves, and opens URL and local file/folder shortcuts via NSWorkspace.
/// Runtime operation is 100% local and offline. Site icon fetching is strictly manual and opt-in from Settings.
///
/// File and folder shortcuts on network shares are never checked on the calling (main) thread: a share whose
/// server has gone away can block a file-system call for tens of seconds. Those paths are checked in the
/// background and `resolve` answers from the last result (see `SlowPathStatus`).
public final class ShortcutService: @unchecked Sendable {
    public typealias PathProbe = @Sendable (String) -> (exists: Bool, isDirectory: Bool)

    private let fileManager: FileManager
    private let isOnSlowVolume: @Sendable (String) -> Bool
    private let probe: PathProbe
    private let probeQueue = DispatchQueue(label: "Orbital.ShortcutService.slowPathProbe", qos: .utility, attributes: .concurrent)

    /// Last background check of a path on a slow volume.
    private struct SlowPathStatus {
        let exists: Bool
        let isDirectory: Bool
    }

    private let lock = NSLock()
    private var slowPathStatus: [String: SlowPathStatus] = [:]
    /// Paths waiting for a background check, grouped by volume.
    private var pendingProbes: [String: Set<String>] = [:]
    /// Volumes with a check running. One at a time per volume, so a dead server ties up at most one thread.
    private var volumesBeingProbed = Set<String>()
    private static let maxRememberedSlowPaths = 512

    /// Called on the main thread when a background check changes what `resolve` reports for a path.
    public var onSlowPathStatusChanged: (@MainActor () -> Void)?

    /// - Parameters:
    ///   - isOnSlowVolume: Whether checking a path could block (defaults to the mount-table check in `VolumeInfo`).
    ///   - probe: How a slow path is checked in the background (defaults to `FileManager.fileExists`).
    public init(
        fileManager: FileManager = .default,
        isOnSlowVolume: (@Sendable (String) -> Bool)? = nil,
        probe: PathProbe? = nil
    ) {
        self.fileManager = fileManager
        self.isOnSlowVolume = isOnSlowVolume ?? { VolumeInfo.isOnSlowVolume($0) }
        self.probe = probe ?? { path in
            var isDirectory: ObjCBool = false
            let exists = FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory)
            return (exists, isDirectory.boolValue)
        }
    }

    /// True when `path` is on a network volume, where file-system calls may block (no file-system access).
    public func isSlowPath(_ path: String) -> Bool {
        isOnSlowVolume(path)
    }

    /// Absolute, standardized file URL for a stored path, built without touching the file system.
    /// (`URL(fileURLWithPath:)` without a directory hint stats the path to find out whether it is a folder.)
    static func fileURL(forPath path: String) -> URL {
        URL(filePath: path, directoryHint: .notDirectory).standardizedFileURL
    }

    // MARK: - URL Normalization & Validation

    /// Normalizes user-entered URL input into a valid stored URL string.
    /// Bare domains such as "facebook.com" or "github.com/apple" are normalized with "https://",
    /// while localhost / IPv4 / .local hosts without a scheme default to "http://".
    /// Blocked schemes (javascript:, data:, vbscript:, blob:, file:) and malformed inputs return nil.
    public static func normalizeURLString(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              trimmed.count <= ConfigurationValidator.maxShortcutTargetLength,
              !trimmed.contains("\0"),
              !trimmed.contains("\r"),
              !trimmed.contains("\n") else {
            return nil
        }

        // 1. Explicit "<scheme>://..."
        if let schemeRange = trimmed.range(of: "://") {
            let scheme = String(trimmed[..<schemeRange.lowerBound]).lowercased()
            guard isValidSchemeSyntax(scheme), !ConfigurationValidator.blockedURLSchemes.contains(scheme) else {
                return nil
            }
            let encoded = encodeSpacesInURL(trimmed)
            return ConfigurationValidator.isValidShortcutURL(encoded) ? encoded : nil
        }

        // 2. Contains ":" without "://" — either "<host>:<port>[/path]" or a scheme like "mailto:..." / "x-apple.systempreferences:..."
        // A colon that only appears after the host (in a path, query, or fragment, e.g. "en.wikipedia.org/wiki/Help:Contents")
        // is neither, so such inputs fall through to the bare-domain case below.
        if let colonIndex = trimmed.firstIndex(of: ":"),
           !trimmed[..<colonIndex].contains(where: { $0 == "/" || $0 == "?" || $0 == "#" }) {
            let beforeColon = String(trimmed[..<colonIndex])
            let afterColon = String(trimmed[trimmed.index(after: colonIndex)...])

            if looksLikeHostPort(host: beforeColon, afterColon: afterColon) {
                let prefix = shouldDefaultToHTTP(host: beforeColon) ? "http://" : "https://"
                let candidate = encodeSpacesInURL(prefix + trimmed)
                return ConfigurationValidator.isValidShortcutURL(candidate) ? candidate : nil
            }

            let scheme = beforeColon.lowercased()
            guard isValidSchemeSyntax(scheme), !ConfigurationValidator.blockedURLSchemes.contains(scheme) else {
                return nil
            }
            let encoded = encodeSpacesInURL(trimmed)
            return ConfigurationValidator.isValidShortcutURL(encoded) ? encoded : nil
        }

        // 3. No scheme — treat as bare web host/domain (e.g. "facebook.com", "localhost/admin", "example.com#top").
        // (Hosts with a port were handled above, because their colon comes before any "/", "?", or "#".)
        let hostOnly = String(trimmed.prefix { $0 != "/" && $0 != "?" && $0 != "#" })
        guard looksLikeBareWebHost(hostOnly) else { return nil }

        let prefix = shouldDefaultToHTTP(host: hostOnly) ? "http://" : "https://"
        let candidate = encodeSpacesInURL(prefix + trimmed)
        return ConfigurationValidator.isValidShortcutURL(candidate) ? candidate : nil
    }

    /// Returns a specific, human-readable validation failure reason for the Settings editor, or nil when valid.
    public static func validationMessage(forTarget raw: String, kind: ShortcutTargetKind) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        switch kind {
        case .url:
            if trimmed.isEmpty {
                return "Enter a website or URL (for example, https://facebook.com)."
            }
            if trimmed.count > ConfigurationValidator.maxShortcutTargetLength {
                return "URL is too long (maximum \(ConfigurationValidator.maxShortcutTargetLength) characters)."
            }
            if let colonIdx = trimmed.firstIndex(of: ":") {
                let scheme = String(trimmed[..<colonIdx]).lowercased()
                if scheme == "file" {
                    return "Switch to File or Folder mode to add a local file or folder shortcut."
                }
                if ConfigurationValidator.blockedURLSchemes.contains(scheme) {
                    return "URLs using “\(scheme):” are blocked for safety."
                }
            }
            if normalizeURLString(trimmed) == nil {
                return "Enter a valid website (e.g. https://facebook.com) or app URL (e.g. obsidian://...)."
            }
            return nil

        case .filePath:
            if trimmed.isEmpty {
                return "Choose a file or folder, or enter a full path starting with /."
            }
            let expanded = expandTildePath(trimmed)
            if !ConfigurationValidator.isValidShortcutFilePath(expanded) {
                return "Enter a full path starting with / or ~ (for example, ~/Documents)."
            }
            return nil
        }
    }

    /// Expands a leading `~` in user-entered file paths so users can type `~/Documents` cleanly.
    public static func expandTildePath(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("~") else { return trimmed }
        return (trimmed as NSString).expandingTildeInPath
    }

    // MARK: - Smart Naming & Symbols

    private static let wellKnownDomainNames: [String: String] = [
        "github": "GitHub",
        "gitlab": "GitLab",
        "youtube": "YouTube",
        "youtu": "YouTube",
        "linkedin": "LinkedIn",
        "chatgpt": "ChatGPT",
        "openai": "OpenAI",
        "icloud": "iCloud",
        "whatsapp": "WhatsApp",
        "stackoverflow": "Stack Overflow",
        "macrumors": "MacRumors",
        "onenote": "OneNote",
        "onedrive": "OneDrive",
        "sharepoint": "SharePoint",
        "paypal": "PayPal",
        "ebay": "eBay",
        "imdb": "IMDb",
        "bbc": "BBC",
        "cnn": "CNN",
        "aws": "AWS",
        "gcp": "GCP",
        "x": "X"
    ]

    private static let twoPartPublicSuffixes: Set<String> = [
        "co.uk", "org.uk", "gov.uk", "ac.uk",
        "com.au", "net.au", "org.au", "gov.au", "edu.au",
        "co.jp", "ne.jp", "or.jp",
        "co.nz", "co.kr", "co.in", "com.br", "com.cn", "com.hk", "com.sg", "com.tw", "com.mx"
    ]

    /// Derives a friendly default display name from a URL or file path.
    public static func suggestedName(forTarget raw: String, kind: ShortcutTargetKind, fileManager: FileManager = .default) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        switch kind {
        case .url:
            guard let normalized = normalizeURLString(trimmed),
                  let url = URL(string: normalized),
                  let scheme = url.scheme?.lowercased() else {
                return nil
            }
            if scheme == "http" || scheme == "https" {
                guard let rawHost = url.host, !rawHost.isEmpty else { return nil }
                return friendlyDomainName(forHost: rawHost)
            }
            if scheme == "shortcuts",
               let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
               let shortcutName = components.queryItems?.first(where: { $0.name.lowercased() == "name" })?.value,
               !shortcutName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return shortcutName.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            if scheme == "mailto" {
                let addr = String(normalized.dropFirst("mailto:".count))
                    .split(separator: "?", maxSplits: 1).first.map(String.init) ?? ""
                if !addr.isEmpty { return addr }
            }
            return scheme.prefix(1).uppercased() + scheme.dropFirst()

        case .filePath:
            let expanded = expandTildePath(trimmed)
            guard expanded.hasPrefix("/") else { return nil }
            if expanded == "/" { return "Macintosh HD" }
            // Asking Finder for a display name touches the file, which can hang on an unreachable network share.
            if !VolumeInfo.isOnSlowVolume(expanded), fileManager.fileExists(atPath: expanded) {
                let display = fileManager.displayName(atPath: expanded).trimmingCharacters(in: .whitespacesAndNewlines)
                if !display.isEmpty { return display }
            }
            let last = (expanded as NSString).lastPathComponent
            return last.isEmpty ? nil : last
        }
    }

    /// Returns a sensible automatic SF Symbol for non-HTTP URL schemes (e.g. mailto:, shortcuts://).
    /// Returns nil for standard http/https websites (which render a crisp monogram tile by default).
    public static func automaticSymbolName(for shortcut: ShortcutReference) -> String? {
        guard shortcut.targetKind == .url,
              let scheme = URL(string: shortcut.target)?.scheme?.lowercased() else {
            return nil
        }
        switch scheme {
        case "http", "https": return nil
        case "mailto": return "envelope.fill"
        case "tel": return "phone.fill"
        case "sms": return "message.fill"
        case "facetime", "facetime-audio": return "video.fill"
        case "shortcuts": return "bolt.fill"
        case "x-apple.systempreferences": return "gearshape.fill"
        case "ssh", "sftp": return "terminal.fill"
        case "maps": return "map.fill"
        default: return "link"
        }
    }

    /// Bold 1-character monogram used for automatic website shortcut tiles when no custom icon or symbol is set.
    public static func monogramText(for shortcut: ShortcutReference) -> String {
        let name = shortcut.name.trimmingCharacters(in: .whitespacesAndNewlines)
        if let first = name.first(where: { $0.isLetter || $0.isNumber }) {
            return String(first).uppercased()
        }
        if let host = URL(string: shortcut.target)?.host {
            let cleaned = host.lowercased().hasPrefix("www.") ? String(host.dropFirst(4)) : host
            if let first = cleaned.first(where: { $0.isLetter || $0.isNumber }) {
                return String(first).uppercased()
            }
        }
        return "W"
    }

    // MARK: - Resolution & Launching

    public func resolve(_ reference: ShortcutReference) -> ShortcutResolution {
        switch reference.targetKind {
        case .url:
            guard ConfigurationValidator.isValidShortcutURL(reference.target),
                  let url = URL(string: reference.target) else {
                return .missing(reason: "The shortcut URL ‘\(reference.target)’ is not valid.")
            }
            return .availableURL(url)

        case .filePath:
            let stdURL = Self.fileURL(forPath: reference.target)
            let path = stdURL.path
            if isOnSlowVolume(path) {
                return resolveWithoutBlocking(path: path, url: stdURL, reference: reference)
            }
            var isDir: ObjCBool = false
            guard fileManager.fileExists(atPath: path, isDirectory: &isDir) else {
                return .missing(reason: "File or folder could not be found at ‘\(reference.target)’.")
            }
            return .availableFile(
                URL(filePath: path, directoryHint: isDir.boolValue ? .isDirectory : .notDirectory),
                isDirectory: isDir.boolValue
            )
        }
    }

    // MARK: - Slow (Network) Volumes

    /// Answers from the last background check and schedules a fresh one. Until a path has been checked it is
    /// assumed to be there (opening it reports a clear error if it is not), which keeps the launcher instant.
    private func resolveWithoutBlocking(path: String, url: URL, reference: ShortcutReference) -> ShortcutResolution {
        lock.lock()
        let known = slowPathStatus[path]
        lock.unlock()
        requestProbe(of: path)

        guard let known else {
            // No folder-or-file check yet: a name without an extension is most likely a folder.
            return .availableFile(url, isDirectory: url.pathExtension.isEmpty)
        }
        guard known.exists else {
            return .missing(reason: "‘\(reference.target)’ could not be reached. If it is on a network drive, check that the drive is connected.")
        }
        return .availableFile(
            URL(filePath: path, directoryHint: known.isDirectory ? .isDirectory : .notDirectory),
            isDirectory: known.isDirectory
        )
    }

    private func requestProbe(of path: String) {
        let volume = VolumeInfo.mountPoint(containing: path) ?? "/"
        lock.lock()
        pendingProbes[volume, default: []].insert(path)
        let shouldStart = volumesBeingProbed.insert(volume).inserted
        lock.unlock()
        guard shouldStart else { return } // The running check for this volume picks the path up next.
        probeQueue.async { [weak self] in
            self?.drainProbes(onVolume: volume)
        }
    }

    /// Checks every pending path on one volume, one after another, off the main thread.
    private func drainProbes(onVolume volume: String) {
        while true {
            lock.lock()
            let batch = pendingProbes.removeValue(forKey: volume) ?? []
            if batch.isEmpty {
                volumesBeingProbed.remove(volume)
                lock.unlock()
                return
            }
            lock.unlock()

            var changed = false
            for path in batch.sorted() {
                let result = probe(path)
                let status = SlowPathStatus(exists: result.exists, isDirectory: result.isDirectory)
                lock.lock()
                let previous = slowPathStatus[path]
                if previous == nil, slowPathStatus.count >= Self.maxRememberedSlowPaths {
                    slowPathStatus.removeAll(keepingCapacity: true)
                }
                slowPathStatus[path] = status
                lock.unlock()
                if previous?.exists != status.exists || previous?.isDirectory != status.isDirectory {
                    changed = true
                }
            }
            if changed {
                DispatchQueue.main.async { [weak self] in
                    MainActor.assumeIsolated {
                        self?.onSlowPathStatusChanged?()
                    }
                }
            }
        }
    }

    /// Waits until no background checks are running (tests only).
    func waitForSlowPathChecksForTesting(timeout: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        repeat {
            lock.lock()
            let idle = volumesBeingProbed.isEmpty
            lock.unlock()
            if idle { return true }
            Thread.sleep(forTimeInterval: 0.01)
        } while Date() < deadline
        return false
    }

    /// Opens a URL shortcut in the macOS default browser/handler or opens a local file/folder in its default app/Finder.
    @MainActor
    public func launch(
        _ reference: ShortcutReference,
        completion: @escaping @MainActor (Result<URL, ShortcutLaunchError>) -> Void
    ) {
        let resolution = resolve(reference)
        guard let url = resolution.resolvedURL else {
            if case .missing(let reason) = resolution {
                completion(.failure(.targetMissing(name: reference.name, reason: reason)))
            } else {
                completion(.failure(.targetMissing(name: reference.name, reason: "Shortcut target is unavailable.")))
            }
            return
        }

        let name = reference.name
        let open: @Sendable () -> Void = {
            let openConfig = NSWorkspace.OpenConfiguration()
            openConfig.activates = true
            openConfig.addsToRecentItems = false
            NSWorkspace.shared.open(url, configuration: openConfig) { _, error in
                Task { @MainActor in
                    if let error {
                        completion(.failure(.launchFailed(name: name, reason: error.localizedDescription)))
                    } else {
                        completion(.success(url))
                    }
                }
            }
        }

        if url.isFileURL && isOnSlowVolume(url.path) {
            // Launch Services may look at the file before handing it to its app; on a share whose server has
            // gone away that look can hang, so it must not happen on the main thread.
            DispatchQueue.global(qos: .userInitiated).async(execute: open)
        } else {
            open()
        }
    }

    /// Presents a native NSOpenPanel to choose any local file or directory for a shortcut.
    @MainActor
    public func chooseFileOrFolderViaPanel(parentWindow: NSWindow? = nil) -> (path: String, displayName: String)? {
        let panel = NSOpenPanel()
        panel.title = "Choose File or Folder"
        panel.prompt = "Select"
        panel.allowsMultipleSelection = false
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.treatsFilePackagesAsDirectories = false

        NSApp.activate()
        parentWindow?.makeKeyAndOrderFront(nil)
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        let stdPath = url.standardizedFileURL.path
        let name = Self.suggestedName(forTarget: stdPath, kind: .filePath, fileManager: fileManager)
            ?? url.lastPathComponent
        return (stdPath, name)
    }

    // MARK: - Private Helpers

    private static func isValidSchemeSyntax(_ scheme: String) -> Bool {
        guard let first = scheme.unicodeScalars.first, CharacterSet.letters.contains(first) else { return false }
        return scheme.unicodeScalars.allSatisfy {
            CharacterSet.alphanumerics.contains($0) || $0 == "+" || $0 == "-" || $0 == "."
        }
    }

    private static func looksLikeHostPort(host: String, afterColon: String) -> Bool {
        guard !host.isEmpty, looksLikeBareWebHost(host) else { return false }
        let portSegment = afterColon.split(whereSeparator: { $0 == "/" || $0 == "?" || $0 == "#" }).first.map(String.init) ?? ""
        guard !portSegment.isEmpty, portSegment.allSatisfy(\.isNumber), let port = Int(portSegment) else {
            return false
        }
        return (1...65535).contains(port)
    }

    private static func looksLikeBareWebHost(_ host: String) -> Bool {
        let lower = host.lowercased()
        guard !lower.isEmpty, !lower.contains(" ") else { return false }
        if lower == "localhost" { return true }
        guard lower.contains(".") else { return false }
        let labels = lower.split(separator: ".", omittingEmptySubsequences: false)
        guard labels.count >= 2, labels.allSatisfy({ !$0.isEmpty }) else { return false }
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-"))
        return labels.allSatisfy { label in
            label.unicodeScalars.allSatisfy { allowed.contains($0) }
        }
    }

    private static func shouldDefaultToHTTP(host: String) -> Bool {
        let lower = host.lowercased()
        if lower == "localhost" || lower.hasSuffix(".local") { return true }
        // IPv4 literal check
        let parts = lower.split(separator: ".")
        if parts.count == 4, parts.allSatisfy({ Int($0).map { (0...255).contains($0) } ?? false }) {
            return true
        }
        return false
    }

    private static func encodeSpacesInURL(_ raw: String) -> String {
        raw.replacingOccurrences(of: " ", with: "%20")
    }

    private static func friendlyDomainName(forHost rawHost: String) -> String {
        let lower = rawHost.lowercased()
        if lower == "localhost" { return "Localhost" }

        var stripped = lower
        if stripped.hasPrefix("www.") {
            stripped = String(stripped.dropFirst(4))
        } else if stripped.hasPrefix("m."), stripped.split(separator: ".").count >= 3 {
            stripped = String(stripped.dropFirst(2))
        }

        let labels = stripped.split(separator: ".").map(String.init)
        guard !labels.isEmpty else { return rawHost }
        // IPv4 address: keep as-is
        if labels.count == 4, labels.allSatisfy({ Int($0) != nil }) {
            return stripped
        }

        let primaryLabel: String
        var subdomain: String?
        if labels.count >= 3 {
            let lastTwo = "\(labels[labels.count - 2]).\(labels[labels.count - 1])"
            if twoPartPublicSuffixes.contains(lastTwo) {
                primaryLabel = labels[labels.count - 3]
                if labels.count >= 4 {
                    subdomain = labels[labels.count - 4]
                }
            } else {
                primaryLabel = labels[labels.count - 2]
                subdomain = labels[labels.count - 3]
            }
        } else if labels.count == 2 {
            primaryLabel = labels[0]
        } else {
            primaryLabel = labels[0]
        }

        let formattedPrimary = wellKnownDomainNames[primaryLabel] ?? capitalizeWord(primaryLabel)
        if let sub = subdomain, !sub.isEmpty, sub != "www" {
            let formattedSub = wellKnownDomainNames[sub] ?? capitalizeWord(sub)
            return "\(formattedPrimary) \(formattedSub)"
        }
        return formattedPrimary
    }

    private static func capitalizeWord(_ word: String) -> String {
        guard let first = word.first else { return word }
        return String(first).uppercased() + word.dropFirst()
    }
}

/// Manual, opt-in favicon fetcher invoked ONLY when the user clicks "Fetch Site Icon" in Settings.
/// Talks directly to the target website (no third-party favicon proxy) using an ephemeral session with strict size/time bounds.
public enum FaviconFetcher {
    public static let maxHTMLBytes = 512 * 1024 // 512 KB
    public static let maxIconBytes = ConfigurationStore.maxCustomIconBytes // 2 MB
    /// Larger "icons" are skipped: real site icons are at most a few hundred pixels, and decoding a huge
    /// (possibly hostile) image just to shrink it to 256×256 would spike memory.
    public static let maxIconPixelDimension = 2_048
    /// Upper bound on the whole fetch (page + every candidate), so the Settings spinner never runs for minutes
    /// when a site is slow or drops packets.
    public static let defaultTimeBudget: TimeInterval = 20
    private static let maxCandidatesToTry = 6

    /// Fetches the best supported raster icon directly from a website and returns validated image bytes.
    /// Throws `CancellationError` promptly when the calling task is cancelled (never a "network failed" error).
    public static func fetchBestIconData(
        for webURL: URL,
        session: URLSession? = nil,
        timeBudget: TimeInterval = defaultTimeBudget
    ) async throws -> Data {
        guard let scheme = webURL.scheme?.lowercased(),
              (scheme == "http" || scheme == "https"),
              let host = webURL.host, !host.isEmpty else {
            throw FaviconFetchError.unsupportedURL
        }
        try Task.checkCancellation()
        let deadline = Date().addingTimeInterval(timeBudget)

        let ownedSession: URLSession?
        let activeSession: URLSession
        if let session {
            ownedSession = nil
            activeSession = session
        } else {
            let cfg = URLSessionConfiguration.ephemeral
            cfg.timeoutIntervalForRequest = 8
            cfg.timeoutIntervalForResource = 12
            cfg.httpCookieAcceptPolicy = .never
            cfg.httpShouldSetCookies = false
            cfg.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
            cfg.urlCache = nil
            let created = URLSession(configuration: cfg)
            ownedSession = created
            activeSession = created
        }
        defer { ownedSession?.finishTasksAndInvalidate() }

        var candidates: [URL] = []
        var networkError: Error?

        // 1. Fetch the target page HTML to discover high-resolution <link rel="apple-touch-icon"> / <link rel="icon"> tags.
        do {
            let (data, response) = try await fetchBoundedData(from: webURL, maxBytes: maxHTMLBytes, allowTruncation: true, session: activeSession, deadline: deadline)
            if let http = response as? HTTPURLResponse, (200..<400).contains(http.statusCode) {
                let contentType = http.value(forHTTPHeaderField: "Content-Type")?.lowercased() ?? ""
                if contentType.hasPrefix("image/"), !contentType.contains("svg"), isUsableRasterImage(data) {
                    return data
                }
                let finalURL = response.url ?? webURL
                if let html = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) {
                    candidates.append(contentsOf: extractIconCandidateURLs(fromHTML: html, baseURL: finalURL))
                }
                candidates.append(contentsOf: fallbackOriginIconURLs(for: finalURL))
            } else {
                candidates.append(contentsOf: fallbackOriginIconURLs(for: webURL))
            }
        } catch {
            try Task.checkCancellation()
            networkError = error
            // Still try origin fallbacks in case the main page failed/timed out or blocked HTML requests.
            candidates.append(contentsOf: fallbackOriginIconURLs(for: webURL))
        }

        let uniqueCandidates = deduplicated(candidates).prefix(maxCandidatesToTry)
        var bestFallback: (data: Data, pixels: Int)?
        var anyHTTPResponse = (networkError == nil)

        for candidate in uniqueCandidates {
            try Task.checkCancellation()
            if Date() >= deadline { break }
            do {
                let (data, response) = try await fetchBoundedData(from: candidate, maxBytes: maxIconBytes, allowTruncation: false, session: activeSession, deadline: deadline)
                anyHTTPResponse = true
                guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                    continue
                }
                let contentType = http.value(forHTTPHeaderField: "Content-Type")?.lowercased() ?? ""
                if contentType.contains("svg") || contentType.contains("html") || contentType.contains("xml") {
                    continue
                }
                guard let dim = rasterImageDimension(data), dim >= 16 else {
                    continue
                }
                // High-res icon found — use immediately.
                if dim >= 64 {
                    return data
                }
                if bestFallback == nil || dim > bestFallback!.pixels {
                    bestFallback = (data, dim)
                }
            } catch {
                try Task.checkCancellation()
                if networkError == nil {
                    networkError = error
                }
            }
        }

        if let bestFallback {
            return bestFallback.data
        }
        if !anyHTTPResponse, let networkError {
            throw FaviconFetchError.networkFailed(networkError.localizedDescription)
        }
        throw FaviconFetchError.iconNotFound
    }

    /// Parses `<link>` elements from HTML and returns resolved candidate icon URLs ordered from highest to lowest quality.
    public static func extractIconCandidateURLs(fromHTML html: String, baseURL: URL) -> [URL] {
        struct ScoredCandidate {
            let url: URL
            let priority: Int
            let sizeHint: Int
            let order: Int
        }

        // Only inspect the head portion when present to stay fast on large pages.
        let searchRegion: String
        if let headEnd = html.range(of: "</head>", options: [.caseInsensitive]) {
            searchRegion = String(html[..<headEnd.upperBound])
        } else {
            searchRegion = String(html.prefix(64_000))
        }

        guard let linkRegex = try? NSRegularExpression(pattern: #"<link\b[^>]*>"#, options: [.caseInsensitive]) else {
            return []
        }

        let nsHTML = searchRegion as NSString
        let matches = linkRegex.matches(in: searchRegion, range: NSRange(location: 0, length: nsHTML.length))
        var scored: [ScoredCandidate] = []

        for (index, match) in matches.enumerated() {
            let tag = nsHTML.substring(with: match.range)
            guard let relRaw = htmlAttribute("rel", inTag: tag)?.lowercased(),
                  let hrefRaw = htmlAttribute("href", inTag: tag)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !hrefRaw.isEmpty else {
                continue
            }

            let relTokens = Set(relRaw.split(whereSeparator: \.isWhitespace).map(String.init))
            let priority: Int
            if relTokens.contains("apple-touch-icon") || relTokens.contains("apple-touch-icon-precomposed") {
                priority = 300
            } else if relTokens.contains("icon") {
                priority = 200
            } else {
                continue
            }

            let typeAttr = htmlAttribute("type", inTag: tag)?.lowercased() ?? ""
            if typeAttr.contains("svg") || hrefRaw.lowercased().hasSuffix(".svg") || hrefRaw.lowercased().contains(".svg?") {
                // Skip vector SVGs that NSImage(data:) cannot decode directly without WebKit.
                continue
            }

            guard let resolved = URL(string: hrefRaw, relativeTo: baseURL)?.absoluteURL,
                  let scheme = resolved.scheme?.lowercased(),
                  scheme == "http" || scheme == "https" else {
                continue
            }

            let sizeHint = parseLargestSize(htmlAttribute("sizes", inTag: tag))
            let ext = resolved.pathExtension.lowercased()
            let formatBonus = (ext == "png" || ext == "webp" || typeAttr.contains("png")) ? 20 : (ext == "ico" ? 0 : 10)
            scored.append(ScoredCandidate(url: resolved, priority: priority + formatBonus, sizeHint: sizeHint, order: index))
        }

        scored.sort { lhs, rhs in
            if lhs.priority != rhs.priority { return lhs.priority > rhs.priority }
            if lhs.sizeHint != rhs.sizeHint { return lhs.sizeHint > rhs.sizeHint }
            return lhs.order < rhs.order
        }
        return deduplicated(scored.map(\.url))
    }

    public static func fallbackOriginIconURLs(for url: URL) -> [URL] {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: true),
              let scheme = components.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              components.host != nil else {
            return []
        }
        components.query = nil
        components.fragment = nil
        let paths = ["/apple-touch-icon.png", "/apple-touch-icon-precomposed.png", "/favicon.ico"]
        return paths.compactMap { path in
            var copy = components
            copy.path = path
            return copy.url
        }
    }

    // MARK: - Helpers

    private static func fetchBoundedData(
        from url: URL,
        maxBytes: Int,
        allowTruncation: Bool,
        session: URLSession,
        deadline: Date
    ) async throws -> (Data, URLResponse) {
        let remaining = deadline.timeIntervalSinceNow
        guard remaining > 0 else { throw URLError(.timedOut) }

        var request = URLRequest(url: url)
        request.timeoutInterval = min(8, remaining)
        request.setValue("Orbital/1.0 (macOS)", forHTTPHeaderField: "User-Agent")
        request.setValue("image/png,image/webp,image/x-icon,image/*;q=0.9,text/html;q=0.8,*/*;q=0.1", forHTTPHeaderField: "Accept")

        let delegate = BoundedDownloadDelegate(maxBytes: maxBytes, allowTruncation: allowTruncation)
        let task = session.dataTask(with: request)
        // `timeoutInterval` only limits idle time between packets; a site trickling bytes could otherwise
        // keep one request alive past the whole budget. The watchdog holds the task weakly.
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + remaining) { [weak task] in
            task?.cancel()
        }
        do {
            return try await delegate.run(task: task)
        } catch let error as URLError where error.code == .cancelled {
            if Task.isCancelled { throw CancellationError() }
            throw URLError(.timedOut) // Cancelled by the watchdog: the time budget ran out.
        }
    }

    private static func isUsableRasterImage(_ data: Data) -> Bool {
        (rasterImageDimension(data) ?? 0) >= 16
    }

    /// Largest pixel dimension of a raster image, read from its header (no full decode).
    /// Returns nil for undecodable data and for images larger than `maxIconPixelDimension`.
    private static func rasterImageDimension(_ data: Data) -> Int? {
        // Reject oversized images from their headers before NSImage could start decoding them.
        if ConfigurationStore.headerPixelSizes(of: data).contains(where: { max($0.width, $0.height) > maxIconPixelDimension }) {
            return nil
        }
        guard let image = NSImage(data: data), image.isValid else { return nil }
        var maxDim = 0
        for rep in image.representations {
            let dim = max(rep.pixelsWide, rep.pixelsHigh)
            if dim > maxDim { maxDim = dim }
        }
        if maxDim > maxIconPixelDimension { return nil }
        if maxDim > 0 { return maxDim }
        let fallback = Int(max(image.size.width, image.size.height))
        return (fallback > 0 && fallback <= maxIconPixelDimension) ? fallback : nil
    }

    private static func htmlAttribute(_ name: String, inTag tag: String) -> String? {
        // Matches name="value", name='value', or name=value
        let pattern = #"\b"# + NSRegularExpression.escapedPattern(for: name) + #"\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s"'=<>`]+))"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return nil }
        let nsTag = tag as NSString
        guard let match = regex.firstMatch(in: tag, range: NSRange(location: 0, length: nsTag.length)) else {
            return nil
        }
        for group in 1...3 {
            let range = match.range(at: group)
            if range.location != NSNotFound {
                return nsTag.substring(with: range)
            }
        }
        return nil
    }

    private static func parseLargestSize(_ raw: String?) -> Int {
        guard let raw else { return 0 }
        var best = 0
        for token in raw.lowercased().split(whereSeparator: \.isWhitespace) {
            let dims = token.split(separator: "x")
            if dims.count == 2, let w = Int(dims[0]), let h = Int(dims[1]) {
                best = max(best, min(w, h))
            }
        }
        return best
    }

    private static func deduplicated(_ urls: [URL]) -> [URL] {
        var seen = Set<String>()
        var result: [URL] = []
        for url in urls {
            if seen.insert(url.absoluteString).inserted {
                result.append(url)
            }
        }
        return result
    }
}

/// Streams a URLSessionDataTask up to `maxBytes`, stopping early (and keeping the prefix for HTML) without
/// buffering unbounded responses into memory.
private final class BoundedDownloadDelegate: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let maxBytes: Int
    private let allowTruncation: Bool
    private let lock = NSLock()
    private var buffer = Data()
    private var response: URLResponse?
    private var exceededLimit = false
    private var continuation: CheckedContinuation<(Data, URLResponse), Error>?
    /// Completion that arrived before the continuation was installed (the task was cancelled before it started).
    private var earlyResult: Result<(Data, URLResponse), Error>?

    init(maxBytes: Int, allowTruncation: Bool) {
        self.maxBytes = maxBytes
        self.allowTruncation = allowTruncation
    }

    func run(task: URLSessionDataTask) async throws -> (Data, URLResponse) {
        // Attach the delegate before a cancellation handler can call `task.cancel()`, so the completion callback
        // is always delivered here; `earlyResult` covers a completion that arrives before the continuation exists.
        // Without both, a fetch cancelled right as it started could leave its continuation (and task) hanging forever.
        task.delegate = self
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { cont in
                lock.lock()
                if let earlyResult {
                    self.earlyResult = nil
                    lock.unlock()
                    cont.resume(with: earlyResult)
                    return
                }
                self.continuation = cont
                lock.unlock()
                task.resume()
            }
        } onCancel: {
            task.cancel()
        }
    }

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        if !allowTruncation && response.expectedContentLength > Int64(maxBytes) {
            lock.lock()
            self.response = response
            self.exceededLimit = true
            lock.unlock()
            completionHandler(.cancel)
            return
        }
        lock.lock()
        self.response = response
        if response.expectedContentLength > 0 && response.expectedContentLength <= Int64(maxBytes) {
            buffer.reserveCapacity(Int(response.expectedContentLength))
        }
        lock.unlock()
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        lock.lock()
        let remaining = maxBytes - buffer.count
        if remaining > 0 {
            if data.count <= remaining {
                buffer.append(data)
            } else {
                if allowTruncation {
                    buffer.append(data.prefix(remaining))
                }
                exceededLimit = true
            }
        } else {
            exceededLimit = true
        }
        let shouldCancel = exceededLimit
        lock.unlock()
        if shouldCancel {
            dataTask.cancel()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock()
        let result = completionResult(error: error)
        // Release the buffered body as soon as it has been handed over.
        buffer = Data()
        guard let cont = continuation else {
            earlyResult = result
            lock.unlock()
            return
        }
        continuation = nil
        lock.unlock()
        cont.resume(with: result)
    }

    /// Must be called with `lock` held.
    private func completionResult(error: Error?) -> Result<(Data, URLResponse), Error> {
        if exceededLimit {
            if allowTruncation, let response {
                return .success((buffer, response))
            }
            return .failure(URLError(.dataLengthExceedsMaximum))
        }
        if let error {
            return .failure(error)
        }
        if let response {
            return .success((buffer, response))
        }
        return .failure(URLError(.badServerResponse))
    }
}
