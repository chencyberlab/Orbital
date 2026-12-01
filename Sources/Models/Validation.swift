import Foundation

public enum ConfigurationValidationError: Error, LocalizedError, Equatable, Sendable {
    case unsupportedSchemaVersion(Int)
    case fileTooLarge(bytes: Int, maxBytes: Int)
    case invalidHotkey(String)
    case outOfRange(field: String, value: Double, allowed: ClosedRange<Double>)
    case duplicatePageID(UUID)
    case duplicateRingID(UUID)
    case duplicateItemID(UUID)
    case duplicateWidgetID(UUID)
    case tooManyWidgets(count: Int, maxCount: Int)
    case folderNestingTooDeep(maxDepth: Int)
    case cycleDetected(pageID: UUID)
    case emptyPageName(pageID: UUID)
    case emptyRingName(ringID: UUID)
    case emptyShortcutName(itemID: UUID)
    case invalidApplicationPath(itemID: UUID, path: String)
    case invalidShortcutTarget(itemID: UUID, target: String)
    case invalidCustomIconFilename(pageID: UUID, filename: String)
    case invalidShortcutCustomIconFilename(itemID: UUID, filename: String)
    case tooManyNodes(count: Int, maxCount: Int)

    public var errorDescription: String? {
        switch self {
        case .unsupportedSchemaVersion(let v):
            return "Unsupported configuration schema version \(v)."
        case .fileTooLarge(let bytes, let maxBytes):
            return "Configuration file size (\(bytes) bytes) exceeds the allowed limit (\(maxBytes) bytes)."
        case .invalidHotkey(let reason):
            return "Invalid shortcut: \(reason)."
        case .outOfRange(let field, let value, let allowed):
            return "\(field) (\(value)) is outside the allowed range \(allowed.lowerBound)...\(allowed.upperBound)."
        case .duplicatePageID(let id):
            return "Duplicate page identifier detected (\(id.uuidString))."
        case .duplicateRingID(let id):
            return "Duplicate ring identifier detected (\(id.uuidString))."
        case .duplicateItemID(let id):
            return "Duplicate item identifier detected (\(id.uuidString))."
        case .duplicateWidgetID(let id):
            return "Duplicate widget identifier detected (\(id.uuidString))."
        case .tooManyWidgets(let count, let maxCount):
            return "Too many side widgets configured (\(count), maximum \(maxCount))."
        case .folderNestingTooDeep(let maxDepth):
            return "Folder hierarchy exceeds maximum allowed depth (\(maxDepth))."
        case .cycleDetected(let id):
            return "Folder hierarchy contains a cycle involving page \(id.uuidString)."
        case .emptyPageName:
            return "A page or folder name cannot be empty."
        case .emptyRingName:
            return "A ring name cannot be empty."
        case .emptyShortcutName:
            return "A shortcut name cannot be empty."
        case .invalidApplicationPath(_, let path):
            return "Invalid application path '\(path)'."
        case .invalidShortcutTarget(_, let target):
            return "Invalid shortcut target '\(target)'."
        case .invalidCustomIconFilename(_, let filename):
            return "Invalid custom icon filename '\(filename)'."
        case .invalidShortcutCustomIconFilename(_, let filename):
            return "Invalid shortcut icon filename '\(filename)'."
        case .tooManyNodes(let count, let maxCount):
            return "Configuration contains too many items (\(count), maximum \(maxCount))."
        }
    }
}

public enum ConfigurationValidator {
    /// Largest `config.json` Orbital loads (saving refuses to write anything bigger). Room for the maximum item
    /// count even when many shortcuts carry long URLs.
    public static let maxImportBytes = 8 * 1024 * 1024 // 8 MB
    public static let maxFolderDepth = 12
    public static let maxTotalNodes = 2_000
    public static let maxShortcutTargetLength = 2_048
    public static let radiusOverrideRange: ClosedRange<Double> = 30...1_200

    /// Schemes rejected for URL shortcuts (script execution or local file URLs that should use `.filePath`).
    public static let blockedURLSchemes: Set<String> = [
        "javascript",
        "vbscript",
        "data",
        "blob",
        "file"
    ]

    public static func validateRawDataSize(_ data: Data, maxBytes: Int = maxImportBytes) throws {
        if data.count > maxBytes {
            throw ConfigurationValidationError.fileTooLarge(bytes: data.count, maxBytes: maxBytes)
        }
    }

    public static func validateSchemaVersion(_ config: OrbitalConfiguration) throws {
        guard config.schemaVersion >= 1 && config.schemaVersion <= OrbitalConfiguration.currentSchemaVersion else {
            throw ConfigurationValidationError.unsupportedSchemaVersion(config.schemaVersion)
        }
    }

    public static func validate(_ config: OrbitalConfiguration) throws {
        try validateSchemaVersion(config)

        if let reason = config.hotkey.validationFailureReason {
            throw ConfigurationValidationError.invalidHotkey(reason)
        }

        let app = config.appearance
        try checkRange("iconSize", app.iconSize, AppearanceConfiguration.iconSizeRange)
        try checkRange("minimumItemSpacing", app.minimumItemSpacing, AppearanceConfiguration.minimumItemSpacingRange)
        try checkRange("ringSpacing", app.ringSpacing, AppearanceConfiguration.ringSpacingRange)
        try checkRange("startingAngleDegrees", app.startingAngleDegrees, AppearanceConfiguration.startingAngleRange)
        try checkRange("opacity", app.opacity, AppearanceConfiguration.opacityRange)
        try checkRange("hoverScale", app.hoverScale, AppearanceConfiguration.hoverScaleRange)

        if config.widgets.items.count > WidgetConfiguration.maxWidgetCount {
            throw ConfigurationValidationError.tooManyWidgets(
                count: config.widgets.items.count,
                maxCount: WidgetConfiguration.maxWidgetCount
            )
        }
        var seenWidgetIDs = Set<UUID>()
        for widget in config.widgets.items {
            if !seenWidgetIDs.insert(widget.id).inserted {
                throw ConfigurationValidationError.duplicateWidgetID(widget.id)
            }
        }

        var seenPageIDs = Set<UUID>()
        var seenRingIDs = Set<UUID>()
        var seenItemIDs = Set<UUID>()
        var activeAncestors = Set<UUID>()
        var totalNodes = 0

        try validatePage(
            config.root,
            depth: 0,
            seenPageIDs: &seenPageIDs,
            seenRingIDs: &seenRingIDs,
            seenItemIDs: &seenItemIDs,
            activeAncestors: &activeAncestors,
            totalNodes: &totalNodes
        )
    }

    public static func isSafeIconFilename(_ filename: String) -> Bool {
        guard !filename.isEmpty, filename.count <= 128 else { return false }
        if filename.contains("/") || filename.contains("\\") || filename.contains("..") || filename.hasPrefix(".") {
            return false
        }
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_."))
        return filename.unicodeScalars.allSatisfy { allowed.contains($0) }
    }

    /// Validates a stored URL shortcut target (must already include a valid non-blocked scheme).
    public static func isValidShortcutURL(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              trimmed.count <= maxShortcutTargetLength,
              !trimmed.contains("\0"),
              !trimmed.contains("\r"),
              !trimmed.contains("\n"),
              trimmed == raw else {
            return false
        }
        guard let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              !scheme.isEmpty,
              !blockedURLSchemes.contains(scheme) else {
            return false
        }
        // RFC 3986 scheme syntax: ALPHA *( ALPHA / DIGIT / "+" / "-" / "." )
        guard let firstScalar = scheme.unicodeScalars.first,
              CharacterSet.letters.contains(firstScalar),
              scheme.unicodeScalars.allSatisfy({ CharacterSet.alphanumerics.contains($0) || $0 == "+" || $0 == "-" || $0 == "." }) else {
            return false
        }
        if scheme == "http" || scheme == "https" {
            guard let host = url.host, !host.isEmpty else { return false }
            return true
        }
        // Non-HTTP schemes must still have content after "<scheme>:" (e.g. "mailto:a@b.com", "obsidian://open").
        guard let colonIdx = trimmed.firstIndex(of: ":") else { return false }
        let remainder = trimmed[trimmed.index(after: colonIdx)...]
        let meaningful = remainder.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        return !meaningful.isEmpty
    }

    /// Validates a stored local file or directory shortcut path (must be an absolute POSIX path without NUL).
    public static func isValidShortcutFilePath(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return !trimmed.isEmpty && trimmed.count <= maxShortcutTargetLength && trimmed.hasPrefix("/") && !trimmed.contains("\0")
    }

    public static func isValidShortcutTarget(_ target: String, kind: ShortcutTargetKind) -> Bool {
        switch kind {
        case .url: return isValidShortcutURL(target)
        case .filePath: return isValidShortcutFilePath(target)
        }
    }

    private static func checkRange(_ field: String, _ value: Double, _ range: ClosedRange<Double>) throws {
        guard value.isFinite && range.contains(value) else {
            throw ConfigurationValidationError.outOfRange(field: field, value: value, allowed: range)
        }
    }

    private static func validatePage(
        _ page: OrbitalPage,
        depth: Int,
        seenPageIDs: inout Set<UUID>,
        seenRingIDs: inout Set<UUID>,
        seenItemIDs: inout Set<UUID>,
        activeAncestors: inout Set<UUID>,
        totalNodes: inout Int
    ) throws {
        if depth > maxFolderDepth {
            throw ConfigurationValidationError.folderNestingTooDeep(maxDepth: maxFolderDepth)
        }
        if activeAncestors.contains(page.id) {
            throw ConfigurationValidationError.cycleDetected(pageID: page.id)
        }
        if !seenPageIDs.insert(page.id).inserted {
            throw ConfigurationValidationError.duplicatePageID(page.id)
        }

        if page.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            throw ConfigurationValidationError.emptyPageName(pageID: page.id)
        }

        if let customIcon = page.customIconFilename, !isSafeIconFilename(customIcon) {
            throw ConfigurationValidationError.invalidCustomIconFilename(pageID: page.id, filename: customIcon)
        }

        totalNodes += 1
        if totalNodes > maxTotalNodes {
            throw ConfigurationValidationError.tooManyNodes(count: totalNodes, maxCount: maxTotalNodes)
        }

        activeAncestors.insert(page.id)
        defer { activeAncestors.remove(page.id) }

        for ring in page.rings {
            if !seenRingIDs.insert(ring.id).inserted {
                throw ConfigurationValidationError.duplicateRingID(ring.id)
            }
            if ring.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                throw ConfigurationValidationError.emptyRingName(ringID: ring.id)
            }
            if let v = ring.iconSizeOverride {
                try checkRange("ring.iconSizeOverride", v, AppearanceConfiguration.iconSizeRange)
            }
            if let v = ring.radiusOverride {
                try checkRange("ring.radiusOverride", v, radiusOverrideRange)
            }
            if let v = ring.minimumItemSpacingOverride {
                try checkRange("ring.minimumItemSpacingOverride", v, AppearanceConfiguration.minimumItemSpacingRange)
            }
            if let v = ring.startingAngleDegreesOverride {
                try checkRange("ring.startingAngleDegreesOverride", v, AppearanceConfiguration.startingAngleRange)
            }

            totalNodes += 1
            if totalNodes > maxTotalNodes {
                throw ConfigurationValidationError.tooManyNodes(count: totalNodes, maxCount: maxTotalNodes)
            }

            for item in ring.items {
                if !seenItemIDs.insert(item.id).inserted {
                    throw ConfigurationValidationError.duplicateItemID(item.id)
                }
                totalNodes += 1
                if totalNodes > maxTotalNodes {
                    throw ConfigurationValidationError.tooManyNodes(count: totalNodes, maxCount: maxTotalNodes)
                }

                switch item.kind {
                case .application(let app):
                    let trimmedPath = app.path.trimmingCharacters(in: .whitespacesAndNewlines)
                    if trimmedPath.isEmpty || !trimmedPath.hasPrefix("/") || trimmedPath.contains("\0") {
                        throw ConfigurationValidationError.invalidApplicationPath(itemID: item.id, path: app.path)
                    }
                case .shortcut(let shortcut):
                    if shortcut.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        throw ConfigurationValidationError.emptyShortcutName(itemID: item.id)
                    }
                    if !isValidShortcutTarget(shortcut.target, kind: shortcut.targetKind) {
                        throw ConfigurationValidationError.invalidShortcutTarget(itemID: item.id, target: shortcut.target)
                    }
                    if let customIcon = shortcut.customIconFilename, !isSafeIconFilename(customIcon) {
                        throw ConfigurationValidationError.invalidShortcutCustomIconFilename(itemID: item.id, filename: customIcon)
                    }
                case .folder(let childPage):
                    try validatePage(
                        childPage,
                        depth: depth + 1,
                        seenPageIDs: &seenPageIDs,
                        seenRingIDs: &seenRingIDs,
                        seenItemIDs: &seenItemIDs,
                        activeAncestors: &activeAncestors,
                        totalNodes: &totalNodes
                    )
                }
            }
        }
    }
}

/// Best-effort repair of individually invalid values in an otherwise readable configuration.
///
/// Without this, one out-of-range value (for example a hand-edited `hoverScale` of 1.25) caused the whole
/// file to be treated as corrupted and replaced with starter defaults. Structural problems that cannot be
/// repaired safely (nesting too deep, too many nodes, unsupported schema version) are left for
/// `ConfigurationValidator` to reject.
public enum ConfigurationRepair {
    /// Returns the repaired configuration and one human-readable note per change. No notes means no changes.
    public static func repair(_ config: OrbitalConfiguration) -> (configuration: OrbitalConfiguration, notes: [String]) {
        var repaired = config
        var notes: [String] = []

        if let reason = repaired.hotkey.validationFailureReason {
            notes.append("Shortcut \(repaired.hotkey.displayString) can't be used (\(reason)); restored \(HotkeyConfiguration.defaultHotkey.displayString).")
            repaired.hotkey = .defaultHotkey
        }

        let defaults = AppearanceConfiguration.default
        var appearance = repaired.appearance
        appearance.iconSize = clamped("Icon size", appearance.iconSize, AppearanceConfiguration.iconSizeRange, fallback: defaults.iconSize, &notes)
        appearance.minimumItemSpacing = clamped("Minimum item spacing", appearance.minimumItemSpacing, AppearanceConfiguration.minimumItemSpacingRange, fallback: defaults.minimumItemSpacing, &notes)
        appearance.ringSpacing = clamped("Ring spacing", appearance.ringSpacing, AppearanceConfiguration.ringSpacingRange, fallback: defaults.ringSpacing, &notes)
        appearance.startingAngleDegrees = clamped("Starting angle", appearance.startingAngleDegrees, AppearanceConfiguration.startingAngleRange, fallback: defaults.startingAngleDegrees, &notes)
        appearance.opacity = clamped("Backdrop opacity", appearance.opacity, AppearanceConfiguration.opacityRange, fallback: defaults.opacity, &notes)
        appearance.hoverScale = clamped("Hover scale", appearance.hoverScale, AppearanceConfiguration.hoverScaleRange, fallback: defaults.hoverScale, &notes)
        repaired.appearance = appearance

        var widgets = repaired.widgets
        if widgets.items.count > WidgetConfiguration.maxWidgetCount {
            let excess = widgets.items.count - WidgetConfiguration.maxWidgetCount
            widgets.items = Array(widgets.items.prefix(WidgetConfiguration.maxWidgetCount))
            notes.append("Trimmed \(excess) extra side widget\(excess == 1 ? "" : "s") above the maximum of \(WidgetConfiguration.maxWidgetCount).")
        }
        var seenWidgetIDs = Set<UUID>()
        for index in widgets.items.indices {
            if !seenWidgetIDs.insert(widgets.items[index].id).inserted {
                let newID = UUID()
                widgets.items[index].id = newID
                seenWidgetIDs.insert(newID)
                notes.append("Side widget “\(widgets.items[index].kind.displayName)” had a duplicate identifier; assigned a new one.")
            }
        }
        repaired.widgets = widgets

        var seenPageIDs = Set<UUID>()
        var seenRingIDs = Set<UUID>()
        var seenItemIDs = Set<UUID>()
        repairPage(
            &repaired.root,
            isRoot: true,
            seenPageIDs: &seenPageIDs,
            seenRingIDs: &seenRingIDs,
            seenItemIDs: &seenItemIDs,
            notes: &notes
        )
        return (repaired, notes)
    }

    private static func clamped(
        _ label: String,
        _ value: Double,
        _ range: ClosedRange<Double>,
        fallback: Double,
        _ notes: inout [String]
    ) -> Double {
        guard value.isFinite else {
            notes.append("\(label) was not a number; reset to \(format(fallback)).")
            return fallback
        }
        guard !range.contains(value) else { return value }
        let result = min(max(value, range.lowerBound), range.upperBound)
        notes.append("\(label) \(format(value)) was outside \(format(range.lowerBound))–\(format(range.upperBound)); set to \(format(result)).")
        return result
    }

    private static func clampedOverride(
        _ label: String,
        _ value: Double?,
        _ range: ClosedRange<Double>,
        _ notes: inout [String]
    ) -> Double? {
        guard let value else { return nil }
        guard value.isFinite else {
            notes.append("\(label) was not a number; reset to automatic.")
            return nil
        }
        guard !range.contains(value) else { return value }
        let result = min(max(value, range.lowerBound), range.upperBound)
        notes.append("\(label) \(format(value)) was outside \(format(range.lowerBound))–\(format(range.upperBound)); set to \(format(result)).")
        return result
    }

    private static func format(_ value: Double) -> String {
        value.rounded() == value ? String(Int(value)) : String(format: "%.2f", value)
    }

    private static func repairPage(
        _ page: inout OrbitalPage,
        isRoot: Bool,
        seenPageIDs: inout Set<UUID>,
        seenRingIDs: inout Set<UUID>,
        seenItemIDs: inout Set<UUID>,
        notes: inout [String]
    ) {
        if !seenPageIDs.insert(page.id).inserted {
            page.id = UUID()
            seenPageIDs.insert(page.id)
            notes.append("Folder “\(page.name)” had a duplicate identifier; assigned a new one.")
        }
        if page.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            page.name = isRoot ? "Root" : "Untitled Folder"
            notes.append("A folder had an empty name; renamed to “\(page.name)”.")
        }
        if let filename = page.customIconFilename, !ConfigurationValidator.isSafeIconFilename(filename) {
            page.customIconFilename = nil
            notes.append("Folder “\(page.name)” referenced an unsafe icon file name; reverted to its symbol.")
        }

        for ringIndex in page.rings.indices {
            var ring = page.rings[ringIndex]
            if !seenRingIDs.insert(ring.id).inserted {
                ring.id = UUID()
                seenRingIDs.insert(ring.id)
                notes.append("Ring “\(ring.name)” had a duplicate identifier; assigned a new one.")
            }
            if ring.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                ring.name = ringIndex == 0 ? "Inner Ring" : "Ring \(ringIndex + 1)"
                notes.append("A ring in “\(page.name)” had an empty name; renamed to “\(ring.name)”.")
            }
            let prefix = "Ring “\(ring.name)”"
            ring.iconSizeOverride = clampedOverride("\(prefix) icon size", ring.iconSizeOverride, AppearanceConfiguration.iconSizeRange, &notes)
            ring.radiusOverride = clampedOverride("\(prefix) radius", ring.radiusOverride, ConfigurationValidator.radiusOverrideRange, &notes)
            ring.minimumItemSpacingOverride = clampedOverride("\(prefix) item spacing", ring.minimumItemSpacingOverride, AppearanceConfiguration.minimumItemSpacingRange, &notes)
            ring.startingAngleDegreesOverride = clampedOverride("\(prefix) starting angle", ring.startingAngleDegreesOverride, AppearanceConfiguration.startingAngleRange, &notes)

            var keptItems: [OrbitalItem] = []
            keptItems.reserveCapacity(ring.items.count)
            for var item in ring.items {
                if !seenItemIDs.insert(item.id).inserted {
                    item.id = UUID()
                    seenItemIDs.insert(item.id)
                    notes.append("“\(item.displayName)” had a duplicate identifier; assigned a new one.")
                }
                switch item.kind {
                case .application(let app):
                    let trimmedPath = app.path.trimmingCharacters(in: .whitespacesAndNewlines)
                    if trimmedPath.isEmpty || !trimmedPath.hasPrefix("/") || trimmedPath.contains("\0") {
                        notes.append("Removed “\(app.name)” because its application path ‘\(app.path)’ is not a valid absolute path.")
                        continue
                    }
                case .shortcut(var shortcut):
                    let trimmedTarget = shortcut.target.trimmingCharacters(in: .whitespacesAndNewlines)
                    switch shortcut.targetKind {
                    case .url:
                        if !ConfigurationValidator.isValidShortcutURL(shortcut.target) {
                            if let repairedURL = ShortcutService.normalizeURLString(trimmedTarget),
                               ConfigurationValidator.isValidShortcutURL(repairedURL) {
                                notes.append("Shortcut “\(shortcut.name.isEmpty ? repairedURL : shortcut.name)” had a malformed URL; repaired to ‘\(repairedURL)’.")
                                shortcut.target = repairedURL
                            } else {
                                notes.append("Removed shortcut “\(shortcut.name.isEmpty ? shortcut.target : shortcut.name)” because its URL ‘\(shortcut.target)’ is not valid.")
                                continue
                            }
                        }
                    case .filePath:
                        // Hand-edited files may use "~/Documents"; expand it rather than dropping the shortcut.
                        let expandedTarget = ShortcutService.expandTildePath(trimmedTarget)
                        if !ConfigurationValidator.isValidShortcutFilePath(expandedTarget) {
                            notes.append("Removed shortcut “\(shortcut.name.isEmpty ? shortcut.target : shortcut.name)” because its path ‘\(shortcut.target)’ is not a valid absolute path.")
                            continue
                        }
                        if expandedTarget != shortcut.target {
                            if trimmedTarget.hasPrefix("~") {
                                notes.append("Shortcut “\(shortcut.name.isEmpty ? expandedTarget : shortcut.name)” used ‘\(trimmedTarget)’; expanded to ‘\(expandedTarget)’.")
                            }
                            shortcut.target = expandedTarget
                        }
                    }
                    if shortcut.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        shortcut.name = ShortcutService.suggestedName(forTarget: shortcut.target, kind: shortcut.targetKind) ?? "Untitled Shortcut"
                        notes.append("A shortcut had an empty name; renamed to “\(shortcut.name)”.")
                    }
                    if let filename = shortcut.customIconFilename, !ConfigurationValidator.isSafeIconFilename(filename) {
                        shortcut.customIconFilename = nil
                        notes.append("Shortcut “\(shortcut.name)” referenced an unsafe icon file name; reverted to its default icon.")
                    }
                    item.kind = .shortcut(shortcut)
                case .folder(var child):
                    repairPage(
                        &child,
                        isRoot: false,
                        seenPageIDs: &seenPageIDs,
                        seenRingIDs: &seenRingIDs,
                        seenItemIDs: &seenItemIDs,
                        notes: &notes
                    )
                    item.kind = .folder(child)
                }
                keptItems.append(item)
            }
            ring.items = keptItems
            page.rings[ringIndex] = ring
        }
    }
}
