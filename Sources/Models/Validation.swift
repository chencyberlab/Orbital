import Foundation

public enum ConfigurationValidationError: Error, LocalizedError, Equatable, Sendable {
    case unsupportedSchemaVersion(Int)
    case fileTooLarge(bytes: Int, maxBytes: Int)
    case invalidHotkey(String)
    case outOfRange(field: String, value: Double, allowed: ClosedRange<Double>)
    case duplicatePageID(UUID)
    case duplicateRingID(UUID)
    case duplicateItemID(UUID)
    case folderNestingTooDeep(maxDepth: Int)
    case cycleDetected(pageID: UUID)
    case emptyPageName(pageID: UUID)
    case emptyRingName(ringID: UUID)
    case invalidApplicationPath(itemID: UUID, path: String)
    case invalidCustomIconFilename(pageID: UUID, filename: String)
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
        case .folderNestingTooDeep(let maxDepth):
            return "Folder hierarchy exceeds maximum allowed depth (\(maxDepth))."
        case .cycleDetected(let id):
            return "Folder hierarchy contains a cycle involving page \(id.uuidString)."
        case .emptyPageName:
            return "A page or folder name cannot be empty."
        case .emptyRingName:
            return "A ring name cannot be empty."
        case .invalidApplicationPath(_, let path):
            return "Invalid application path '\(path)'."
        case .invalidCustomIconFilename(_, let filename):
            return "Invalid custom icon filename '\(filename)'."
        case .tooManyNodes(let count, let maxCount):
            return "Configuration contains too many items (\(count), maximum \(maxCount))."
        }
    }
}

public enum ConfigurationValidator {
    public static let maxImportBytes = 2 * 1024 * 1024 // 2 MB
    public static let maxFolderDepth = 12
    public static let maxTotalNodes = 2_000
    public static let radiusOverrideRange: ClosedRange<Double> = 30...1_200

    public static func validateRawDataSize(_ data: Data) throws {
        if data.count > maxImportBytes {
            throw ConfigurationValidationError.fileTooLarge(bytes: data.count, maxBytes: maxImportBytes)
        }
    }

    public static func validate(_ config: OrbitalConfiguration) throws {
        guard config.schemaVersion >= 1 && config.schemaVersion <= OrbitalConfiguration.currentSchemaVersion else {
            throw ConfigurationValidationError.unsupportedSchemaVersion(config.schemaVersion)
        }

        if !config.hotkey.isValid {
            throw ConfigurationValidationError.invalidHotkey("Shortcut must include at least one modifier key and a non-modifier key")
        }

        let app = config.appearance
        try checkRange("iconSize", app.iconSize, AppearanceConfiguration.iconSizeRange)
        try checkRange("minimumItemSpacing", app.minimumItemSpacing, AppearanceConfiguration.minimumItemSpacingRange)
        try checkRange("ringSpacing", app.ringSpacing, AppearanceConfiguration.ringSpacingRange)
        try checkRange("startingAngleDegrees", app.startingAngleDegrees, AppearanceConfiguration.startingAngleRange)
        try checkRange("opacity", app.opacity, AppearanceConfiguration.opacityRange)
        try checkRange("hoverScale", app.hoverScale, AppearanceConfiguration.hoverScaleRange)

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
