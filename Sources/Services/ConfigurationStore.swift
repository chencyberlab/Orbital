import AppKit
import Foundation

public struct ConfigurationLoadReport: Equatable, Sendable {
    public let configuration: OrbitalConfiguration
    public let recoveredFromCorruption: Bool
    public let corruptedBackupPath: String?
    public let errorMessage: String?
    public let createdDefault: Bool
    /// Individual invalid values that were repaired in place (the file was otherwise kept).
    public var repairNotes: [String] = []
    /// Copy of the original file taken before repaired values were saved.
    public var preRepairBackupPath: String?
    /// The file was written by a newer Orbital version (unsupported schema), not damaged.
    public var savedByNewerVersion = false
}

/// Result of importing a configuration backup.
public struct ConfigurationImportResult: Equatable, Sendable {
    public let configuration: OrbitalConfiguration
    public let repairNotes: [String]
    public let restoredIconFilenames: [String]
}

public enum ConfigurationStoreError: Error, LocalizedError {
    case invalidCustomIcon(String)
    case iconTooLarge(bytes: Int, maxBytes: Int)

    public var errorDescription: String? {
        switch self {
        case .invalidCustomIcon(let msg): return msg
        case .iconTooLarge(let bytes, let maxBytes):
            return "Selected icon image (\(bytes) bytes) exceeds the maximum allowed size (\(maxBytes) bytes)."
        }
    }
}

/// Manages validated, atomic JSON persistence and recovery for Orbital configuration.
/// Supports explicit repo-local development/test directories via CLI `--config-dir` or `ORBITAL_CONFIG_DIR`.
public final class ConfigurationStore: @unchecked Sendable {
    public static let maxCustomIconBytes = 2 * 1024 * 1024 // 2 MB
    public static let configFilename = "config.json"
    public static let iconsDirectoryName = "icons"

    public let configDirectory: URL
    public let configFileURL: URL
    public let iconsDirectoryURL: URL

    private let fileManager: FileManager
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder

    public init(configDirectory: URL? = nil, fileManager: FileManager = .default) {
        self.fileManager = fileManager
        let resolvedDir = configDirectory ?? Self.resolveDefaultConfigDirectory(
            arguments: CommandLine.arguments,
            environment: ProcessInfo.processInfo.environment,
            fileManager: fileManager
        )
        self.configDirectory = resolvedDir
        self.configFileURL = resolvedDir.appendingPathComponent(Self.configFilename, isDirectory: false)
        self.iconsDirectoryURL = resolvedDir.appendingPathComponent(Self.iconsDirectoryName, isDirectory: true)

        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        self.encoder = enc
        self.decoder = JSONDecoder()
    }

    /// Resolution priority:
    /// 1. `--config-dir <path>` CLI argument
    /// 2. `ORBITAL_CONFIG_DIR` environment variable
    /// 3. Standard installed user directory `~/Library/Application Support/Orbital`
    public static func resolveDefaultConfigDirectory(
        arguments: [String],
        environment: [String: String],
        fileManager: FileManager = .default
    ) -> URL {
        if let idx = arguments.firstIndex(of: "--config-dir"), idx + 1 < arguments.count {
            let argPath = arguments[idx + 1].trimmingCharacters(in: .whitespacesAndNewlines)
            if !argPath.isEmpty {
                return URL(fileURLWithPath: argPath, isDirectory: true).standardizedFileURL
            }
        }
        if let envPath = environment["ORBITAL_CONFIG_DIR"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !envPath.isEmpty {
            return URL(fileURLWithPath: envPath, isDirectory: true).standardizedFileURL
        }
        let appSupport = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true).appendingPathComponent("Library/Application Support", isDirectory: true)
        return appSupport.appendingPathComponent("Orbital", isDirectory: true).standardizedFileURL
    }

    public func ensureDirectoriesExist() throws {
        try fileManager.createDirectory(at: configDirectory, withIntermediateDirectories: true)
        try fileManager.createDirectory(at: iconsDirectoryURL, withIntermediateDirectories: true)
    }

    /// Loads configuration from disk. If missing, creates a starter default.
    /// If malformed or invalid, preserves the corrupted file under a timestamped backup inside `configDirectory`
    /// and returns a fresh default without overwriting the preserved original.
    public func load() -> ConfigurationLoadReport {
        guard fileManager.fileExists(atPath: configFileURL.path) else {
            let starter = Self.makeStarterConfiguration()
            do {
                try save(starter)
            } catch {
                // Return in-memory starter even if disk is read-only.
            }
            return ConfigurationLoadReport(
                configuration: starter,
                recoveredFromCorruption: false,
                corruptedBackupPath: nil,
                errorMessage: nil,
                createdDefault: true
            )
        }

        do {
            let data = try Data(contentsOf: configFileURL)
            let (config, repairNotes) = try decodeRepairAndValidate(data: data)
            var report = ConfigurationLoadReport(
                configuration: config,
                recoveredFromCorruption: false,
                corruptedBackupPath: nil,
                errorMessage: nil,
                createdDefault: false
            )
            if !repairNotes.isEmpty {
                // Keep the original next to the repaired file, then persist the repaired values.
                report.preRepairBackupPath = copyConfigFile(prefix: "config.before-repair")
                report.repairNotes = repairNotes
                try? save(config)
            }
            return report
        } catch {
            let backupPath = preserveCorruptedConfigFile()
            let fallback = Self.makeStarterConfiguration()
            do {
                try save(fallback)
            } catch {
                // Keep fallback in memory if write fails.
            }
            var report = ConfigurationLoadReport(
                configuration: fallback,
                recoveredFromCorruption: true,
                corruptedBackupPath: backupPath,
                errorMessage: error.localizedDescription,
                createdDefault: false
            )
            if case ConfigurationValidationError.unsupportedSchemaVersion(let version) = error,
               version > OrbitalConfiguration.currentSchemaVersion {
                report.savedByNewerVersion = true
            }
            return report
        }
    }

    /// Strict decode + validate: any invalid value is an error.
    public func decodeAndValidate(data: Data) throws -> OrbitalConfiguration {
        try ConfigurationValidator.validateRawDataSize(data)
        var config = try decoder.decode(OrbitalConfiguration.self, from: data)
        config = try migrateIfNeeded(config)
        try ConfigurationValidator.validate(config)
        return config
    }

    /// Decodes, repairs individually invalid values (see `ConfigurationRepair`), then validates.
    /// Files from a newer schema version are rejected rather than "repaired".
    public func decodeRepairAndValidate(
        data: Data,
        maxBytes: Int = ConfigurationValidator.maxImportBytes
    ) throws -> (configuration: OrbitalConfiguration, repairNotes: [String]) {
        try ConfigurationValidator.validateRawDataSize(data, maxBytes: maxBytes)
        var config = try decoder.decode(OrbitalConfiguration.self, from: data)
        config = try migrateIfNeeded(config)
        try ConfigurationValidator.validateSchemaVersion(config)
        let (repaired, notes) = ConfigurationRepair.repair(config)
        try ConfigurationValidator.validate(repaired)
        return (repaired, notes)
    }

    public func encode(_ configuration: OrbitalConfiguration) throws -> Data {
        try ConfigurationValidator.validate(configuration)
        return try encoder.encode(configuration)
    }

    /// Validates and writes configuration atomically to `config.json`.
    public func save(_ configuration: OrbitalConfiguration) throws {
        try ensureDirectoriesExist()
        let data = try encode(configuration)
        try atomicWrite(data: data, to: configFileURL)
    }

    /// Upper bound for exported backups, which may embed custom folder icons alongside the configuration.
    public static let maxExportBytes = 24 * 1024 * 1024 // 24 MB

    /// Writes a backup: the configuration JSON plus an `embeddedIcons` map (filename → PNG data) for every
    /// custom folder icon it references, so restoring on another Mac keeps those icons. Older Orbital builds
    /// ignore the extra key.
    public func exportConfiguration(_ configuration: OrbitalConfiguration, to url: URL) throws {
        try ConfigurationValidator.validate(configuration)
        var icons: [String: Data] = [:]
        for filename in configuration.root.referencedCustomIconFilenames {
            if let iconURL = customIconURL(for: filename), let data = try? Data(contentsOf: iconURL) {
                icons[filename] = data
            }
        }
        let document = ExportDocument(configuration: configuration, embeddedIcons: icons.isEmpty ? nil : icons)
        let data = try encoder.encode(document)
        try ConfigurationValidator.validateRawDataSize(data, maxBytes: Self.maxExportBytes)
        try atomicWrite(data: data, to: url)
    }

    public func importConfiguration(from url: URL) throws -> OrbitalConfiguration {
        try importConfigurationWithReport(from: url).configuration
    }

    /// Imports a backup: repairs individually invalid values, validates, then restores any embedded custom
    /// folder icons that are referenced by the configuration and not already present locally.
    public func importConfigurationWithReport(from url: URL) throws -> ConfigurationImportResult {
        let data = try Data(contentsOf: url)
        let (config, notes) = try decodeRepairAndValidate(data: data, maxBytes: Self.maxExportBytes)
        let restored = try restoreEmbeddedIcons(from: data, referencedBy: config)
        return ConfigurationImportResult(configuration: config, repairNotes: notes, restoredIconFilenames: restored)
    }

    /// Deletes stored custom icon files by name (unsafe names are ignored).
    public func removeCustomIcons(named filenames: Set<String>) {
        for filename in filenames {
            guard let url = customIconURL(for: filename) else { continue }
            try? fileManager.removeItem(at: url)
        }
    }

    private func restoreEmbeddedIcons(from data: Data, referencedBy config: OrbitalConfiguration) throws -> [String] {
        guard let embedded = (try? decoder.decode(EmbeddedIconsDocument.self, from: data))?.embeddedIcons,
              !embedded.isEmpty else {
            return []
        }
        let referenced = config.root.referencedCustomIconFilenames
        var restored: [String] = []
        for (filename, rawData) in embedded.sorted(by: { $0.key < $1.key }) where referenced.contains(filename) {
            guard let destination = customIconURL(for: filename),
                  !fileManager.fileExists(atPath: destination.path),
                  rawData.count <= Self.maxCustomIconBytes,
                  let png = try? Self.normalizedIconPNGData(from: rawData) else {
                continue
            }
            try ensureDirectoriesExist()
            try atomicWrite(data: png, to: destination)
            restored.append(filename)
        }
        return restored
    }

    /// Imports an untrusted image file, validates size and decodability, scales down to bounded 256×256 PNG,
    /// and saves inside `<configDirectory>/icons/` returning a safe relative filename.
    public func importCustomIcon(from sourceURL: URL) throws -> String {
        try ensureDirectoriesExist()
        let rawData = try Data(contentsOf: sourceURL)
        let pngData = try Self.normalizedIconPNGData(from: rawData)
        let filename = "folder-\(UUID().uuidString.lowercased()).png"
        let dest = iconsDirectoryURL.appendingPathComponent(filename, isDirectory: false)
        try atomicWrite(data: pngData, to: dest)
        return filename
    }

    /// Validates untrusted image bytes and re-encodes them as an aspect-fit 256×256 PNG.
    static func normalizedIconPNGData(from rawData: Data) throws -> Data {
        if rawData.count > Self.maxCustomIconBytes {
            throw ConfigurationStoreError.iconTooLarge(bytes: rawData.count, maxBytes: Self.maxCustomIconBytes)
        }
        guard let image = NSImage(data: rawData), image.isValid, image.size.width > 0, image.size.height > 0 else {
            throw ConfigurationStoreError.invalidCustomIcon("The selected file is not a valid image.")
        }

        let targetPx = 256
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: targetPx,
            pixelsHigh: targetPx,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else {
            throw ConfigurationStoreError.invalidCustomIcon("Could not allocate bitmap buffer for icon.")
        }
        rep.size = NSSize(width: targetPx, height: targetPx)

        NSGraphicsContext.saveGraphicsState()
        guard let ctx = NSGraphicsContext(bitmapImageRep: rep) else {
            NSGraphicsContext.restoreGraphicsState()
            throw ConfigurationStoreError.invalidCustomIcon("Could not create graphics context for icon.")
        }
        NSGraphicsContext.current = ctx
        ctx.imageInterpolation = .high

        // Aspect-fit inside 256×256 canvas
        let aspect = image.size.width / image.size.height
        let drawRect: NSRect
        if aspect >= 1.0 {
            let h = CGFloat(targetPx) / aspect
            drawRect = NSRect(x: 0, y: (CGFloat(targetPx) - h) * 0.5, width: CGFloat(targetPx), height: h)
        } else {
            let w = CGFloat(targetPx) * aspect
            drawRect = NSRect(x: (CGFloat(targetPx) - w) * 0.5, y: 0, width: w, height: CGFloat(targetPx))
        }
        image.draw(in: drawRect, from: .zero, operation: .sourceOver, fraction: 1.0)
        NSGraphicsContext.restoreGraphicsState()

        guard let pngData = rep.representation(using: .png, properties: [:]) else {
            throw ConfigurationStoreError.invalidCustomIcon("Could not encode normalized PNG icon.")
        }
        return pngData
    }

    public func customIconURL(for filename: String) -> URL? {
        guard ConfigurationValidator.isSafeIconFilename(filename) else { return nil }
        let url = iconsDirectoryURL.appendingPathComponent(filename, isDirectory: false).standardizedFileURL
        guard url.path.hasPrefix(iconsDirectoryURL.standardizedFileURL.path + "/") else { return nil }
        return url
    }

    /// Generates a useful default starter configuration using real installed macOS apps when present.
    public static func makeStarterConfiguration(fileManager: FileManager = .default) -> OrbitalConfiguration {
        let preferredInnerApps: [(name: String, bundleID: String, path: String)] = [
            ("Safari", "com.apple.Safari", "/Applications/Safari.app"),
            ("Notes", "com.apple.Notes", "/System/Applications/Notes.app"),
            ("Calendar", "com.apple.iCal", "/System/Applications/Calendar.app"),
            ("Mail", "com.apple.mail", "/System/Applications/Mail.app"),
            ("System Settings", "com.apple.systempreferences", "/System/Applications/System Settings.app")
        ]

        let preferredUtilityApps: [(name: String, bundleID: String, path: String)] = [
            ("Terminal", "com.apple.Terminal", "/System/Applications/Utilities/Terminal.app"),
            ("Activity Monitor", "com.apple.ActivityMonitor", "/System/Applications/Utilities/Activity Monitor.app"),
            ("Calculator", "com.apple.calculator", "/System/Applications/Calculator.app"),
            ("TextEdit", "com.apple.TextEdit", "/System/Applications/TextEdit.app")
        ]

        var innerItems: [OrbitalItem] = []
        for candidate in preferredInnerApps where fileManager.fileExists(atPath: candidate.path) {
            innerItems.append(.application(name: candidate.name, bundleIdentifier: candidate.bundleID, path: candidate.path))
        }

        var utilityItems: [OrbitalItem] = []
        for candidate in preferredUtilityApps where fileManager.fileExists(atPath: candidate.path) {
            utilityItems.append(.application(name: candidate.name, bundleIdentifier: candidate.bundleID, path: candidate.path))
        }

        let utilitiesFolder = OrbitalPage(
            name: "Utilities",
            rings: [OrbitalRing(name: "Inner Ring", items: utilityItems)],
            symbolName: "wrench.and.screwdriver.fill"
        )
        innerItems.append(.folder(page: utilitiesFolder))

        let rootPage = OrbitalPage(
            name: "Root",
            rings: [OrbitalRing(name: "Inner Ring", items: innerItems)]
        )

        return OrbitalConfiguration(
            schemaVersion: OrbitalConfiguration.currentSchemaVersion,
            hotkey: .defaultHotkey,
            behavior: .default,
            appearance: .default,
            root: rootPage
        )
    }

    // MARK: - Helpers

    private func migrateIfNeeded(_ config: OrbitalConfiguration) throws -> OrbitalConfiguration {
        var migrated = config
        migrated.hotkey = HotkeyConfiguration(
            keyCode: config.hotkey.keyCode,
            modifiers: HotkeyConfiguration.normalizedModifiers(config.hotkey.modifiers)
        )
        return migrated
    }

    private func atomicWrite(data: Data, to destination: URL) throws {
        let parent = destination.deletingLastPathComponent()
        try fileManager.createDirectory(at: parent, withIntermediateDirectories: true)
        let tempURL = parent.appendingPathComponent(".\(destination.lastPathComponent).tmp-\(UUID().uuidString)")
        do {
            try data.write(to: tempURL, options: .atomic)
            if fileManager.fileExists(atPath: destination.path) {
                _ = try fileManager.replaceItemAt(destination, withItemAt: tempURL)
            } else {
                try fileManager.moveItem(at: tempURL, to: destination)
            }
        } catch {
            try? fileManager.removeItem(at: tempURL)
            throw error
        }
    }

    private func preserveCorruptedConfigFile() -> String? {
        let backupURL = timestampedBackupURL(prefix: "config.corrupted")
        do {
            try fileManager.moveItem(at: configFileURL, to: backupURL)
            pruneRecoveryBackups(prefix: "config.corrupted")
            return backupURL.path
        } catch {
            return nil
        }
    }

    private func copyConfigFile(prefix: String) -> String? {
        let backupURL = timestampedBackupURL(prefix: prefix)
        do {
            try fileManager.copyItem(at: configFileURL, to: backupURL)
            pruneRecoveryBackups(prefix: prefix)
            return backupURL.path
        } catch {
            return nil
        }
    }

    /// How many automatic recovery copies of each kind (`config.corrupted-*`, `config.before-repair-*`) to keep.
    public static let maxRecoveryBackupsPerKind = 5

    /// Keeps disk usage bounded: deletes all but the newest `maxRecoveryBackupsPerKind` automatic recovery
    /// copies with `prefix`. Names embed a fixed-width timestamp, so lexical order is chronological.
    func pruneRecoveryBackups(prefix: String) {
        guard let names = try? fileManager.contentsOfDirectory(atPath: configDirectory.path) else { return }
        let backups = names
            .filter { $0.hasPrefix(prefix + "-") && $0.hasSuffix(".json") }
            .sorted()
        guard backups.count > Self.maxRecoveryBackupsPerKind else { return }
        for name in backups.dropLast(Self.maxRecoveryBackupsPerKind) {
            try? fileManager.removeItem(at: configDirectory.appendingPathComponent(name, isDirectory: false))
        }
    }

    private func timestampedBackupURL(prefix: String) -> URL {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withFullDate, .withTime, .withDashSeparatorInDate]
        let stamp = formatter.string(from: Date()).replacingOccurrences(of: ":", with: "")
        let backupName = "\(prefix)-\(stamp)-\(UUID().uuidString.prefix(6)).json"
        return configDirectory.appendingPathComponent(backupName, isDirectory: false)
    }
}

/// Backup file layout: the configuration's own top-level keys plus an optional `embeddedIcons` map.
private struct ExportDocument: Encodable {
    let configuration: OrbitalConfiguration
    let embeddedIcons: [String: Data]?

    private enum ExtraKeys: String, CodingKey {
        case embeddedIcons
    }

    func encode(to encoder: Encoder) throws {
        try configuration.encode(to: encoder)
        var container = encoder.container(keyedBy: ExtraKeys.self)
        try container.encodeIfPresent(embeddedIcons, forKey: .embeddedIcons)
    }
}

private struct EmbeddedIconsDocument: Decodable {
    let embeddedIcons: [String: Data]?
}
