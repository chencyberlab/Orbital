import AppKit
import CryptoKit
import Foundation
import ImageIO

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
    /// The file was written by a newer Orbital version (unsupported schema), not damaged. It is left untouched
    /// on disk and protected from being overwritten (see `ConfigurationStore.isProtectingNewerConfiguration`).
    public var savedByNewerVersion = false
    /// Orbital version that wrote that newer file, when it recorded one (e.g. "0.2.0").
    public var newerVersionName: String?
}

/// Result of importing a configuration backup.
public struct ConfigurationImportResult: Equatable, Sendable {
    public let configuration: OrbitalConfiguration
    public let repairNotes: [String]
    public let restoredIconFilenames: [String]
}

/// What an export wrote.
public struct ConfigurationExportSummary: Equatable, Sendable {
    /// Size of the backup file.
    public let byteCount: Int
    /// Custom icons the configuration uses that are in the backup (shared images count once per use).
    public let includedIconCount: Int
    /// Distinct image files stored in the backup (identical icons are stored once).
    public let storedIconCount: Int
    /// Icons the configuration refers to whose files were missing or unreadable, so they are not in the backup.
    public let missingIconFilenames: [String]
}

public enum ConfigurationStoreError: Error, LocalizedError, Equatable {
    case invalidCustomIcon(String)
    case iconTooLarge(bytes: Int, maxBytes: Int)
    /// `config.json` belongs to a newer Orbital and is protected from being overwritten.
    case newerConfigurationProtected(savedBy: String?)
    /// Saving would produce a file larger than Orbital can load back.
    case configurationTooLarge(bytes: Int, maxBytes: Int)

    public var errorDescription: String? {
        switch self {
        case .invalidCustomIcon(let msg): return msg
        case .iconTooLarge(let bytes, let maxBytes):
            return "Selected icon image (\(bytes) bytes) exceeds the maximum allowed size (\(maxBytes) bytes)."
        case .newerConfigurationProtected(let savedBy):
            let writer = savedBy.map { "Orbital \($0)" } ?? "a newer version of Orbital"
            return "Changes can't be saved: your configuration was saved by \(writer), and this is Orbital \(OrbitalVersion.current). "
                + "Update Orbital to keep using it, or use Reset or Import in Backup settings to replace it."
        case .configurationTooLarge(let bytes, let maxBytes):
            let mb = { (value: Int) in String(format: "%.1f MB", Double(value) / 1_048_576) }
            return "This change would make the configuration too large to load again (\(mb(bytes)), maximum \(mb(maxBytes))). "
                + "Remove some items or shorten long URLs."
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

    /// True after `load()` found a `config.json` written by a newer Orbital. That file is left exactly as it is
    /// and `save` refuses to overwrite it, so updating Orbital again brings the user's setup straight back.
    /// Only an explicit replacement (`releaseNewerConfigurationProtection`, used by Reset and Import) lifts it.
    public private(set) var isProtectingNewerConfiguration = false
    public private(set) var protectedNewerVersionName: String?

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
            if case ConfigurationValidationError.unsupportedSchemaVersion(let version) = error,
               version > OrbitalConfiguration.currentSchemaVersion {
                // Written by a newer Orbital, not damaged: never move or overwrite it (that would lose the user's
                // setup when they update again). Run on starter defaults in memory until they do.
                let savedBy = (try? Data(contentsOf: configFileURL)).flatMap { try? decoder.decode(SchemaProbe.self, from: $0) }?
                    .savedByOrbitalVersion
                isProtectingNewerConfiguration = true
                protectedNewerVersionName = savedBy
                var report = ConfigurationLoadReport(
                    configuration: Self.makeStarterConfiguration(),
                    recoveredFromCorruption: true,
                    corruptedBackupPath: nil,
                    errorMessage: error.localizedDescription,
                    createdDefault: false
                )
                report.savedByNewerVersion = true
                report.newerVersionName = savedBy
                return report
            }

            let backupPath = preserveCorruptedConfigFile()
            let fallback = Self.makeStarterConfiguration()
            do {
                try save(fallback)
            } catch {
                // Keep fallback in memory if write fails.
            }
            return ConfigurationLoadReport(
                configuration: fallback,
                recoveredFromCorruption: true,
                corruptedBackupPath: backupPath,
                errorMessage: error.localizedDescription,
                createdDefault: false
            )
        }
    }

    /// Lifts the newer-configuration protection after copying that file to `config.newer-version-*.json`, so
    /// an explicit Reset or Import can replace it. Returns the copy's path (nil when nothing was protected).
    @discardableResult
    public func releaseNewerConfigurationProtection() throws -> String? {
        guard isProtectingNewerConfiguration else { return nil }
        if fileManager.fileExists(atPath: configFileURL.path) {
            guard let copy = copyConfigFile(prefix: "config.newer-version") else {
                throw CocoaError(.fileWriteUnknown, userInfo: [
                    NSLocalizedDescriptionKey: "Could not keep a copy of the configuration saved by the newer version of Orbital."
                ])
            }
            isProtectingNewerConfiguration = false
            protectedNewerVersionName = nil
            return copy
        }
        isProtectingNewerConfiguration = false
        protectedNewerVersionName = nil
        return nil
    }

    /// Strict decode + validate: any invalid value is an error.
    public func decodeAndValidate(data: Data) throws -> OrbitalConfiguration {
        try ConfigurationValidator.validateRawDataSize(data)
        try rejectNewerSchema(in: data)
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
        try rejectNewerSchema(in: data)
        var config = try decoder.decode(OrbitalConfiguration.self, from: data)
        config = try migrateIfNeeded(config)
        try ConfigurationValidator.validateSchemaVersion(config)
        let (repaired, notes) = ConfigurationRepair.repair(config)
        try ConfigurationValidator.validate(repaired)
        return (repaired, notes)
    }

    /// Encodes `config.json`: the configuration written with the oldest schema that can represent it
    /// (`minimumReaderSchemaVersion`, so older Orbital builds keep reading configurations that use no newer
    /// features) and the Orbital version that wrote it.
    public func encode(_ configuration: OrbitalConfiguration) throws -> Data {
        try ConfigurationValidator.validate(configuration)
        return try encoder.encode(ConfigurationDocument(configuration: Self.storedForm(of: configuration)))
    }

    /// Validates and writes configuration atomically to `config.json`.
    public func save(_ configuration: OrbitalConfiguration) throws {
        if isProtectingNewerConfiguration {
            throw ConfigurationStoreError.newerConfigurationProtected(savedBy: protectedNewerVersionName)
        }
        try ensureDirectoriesExist()
        let data = try encode(configuration)
        // Never write a file that `load()` would refuse: that would look like a corrupted configuration next launch.
        if data.count > ConfigurationValidator.maxImportBytes {
            throw ConfigurationStoreError.configurationTooLarge(bytes: data.count, maxBytes: ConfigurationValidator.maxImportBytes)
        }
        try atomicWrite(data: data, to: configFileURL)
    }

    static func storedForm(of configuration: OrbitalConfiguration) -> OrbitalConfiguration {
        var stored = configuration
        if stored.schemaVersion == OrbitalConfiguration.currentSchemaVersion {
            stored.schemaVersion = configuration.minimumReaderSchemaVersion
        }
        return stored
    }

    // MARK: - Backups (Export / Import)

    /// Largest icon embedded in a backup as stored. Orbital's normalized 256×256 PNGs stay under ~265 KB even for
    /// pure noise; a larger file (one placed in the folder by hand) is re-normalized before it is embedded.
    public static let maxEmbeddedIconBytes = 320 * 1024

    /// Size budget for a backup holding `embeddedIconCount` distinct icons: the configuration itself plus each
    /// icon as base64 with its JSON key.
    public static func maxBackupBytes(embeddedIconCount: Int) -> Int {
        let perIcon = (maxEmbeddedIconBytes + 2) / 3 * 4 + 512
        return ConfigurationValidator.maxImportBytes + 1_048_576 + embeddedIconCount * perIcon
    }

    /// Largest backup accepted on import: enough for any configuration Orbital can export, even one where every
    /// item has its own icon. Exports therefore never fail for being too big.
    public static let maxImportBackupBytes = maxBackupBytes(embeddedIconCount: ConfigurationValidator.maxTotalNodes)

    /// Writes a backup: the configuration JSON plus `embeddedIcons` (filename → PNG data) for every custom icon
    /// it uses, so restoring on another Mac keeps them. Identical images are stored once; the other filenames
    /// that use them are listed in `embeddedIconAliases` (filename → stored filename).
    @discardableResult
    public func exportConfiguration(_ configuration: OrbitalConfiguration, to url: URL) throws -> ConfigurationExportSummary {
        try ConfigurationValidator.validate(configuration)
        var icons: [String: Data] = [:]
        var aliases: [String: String] = [:]
        var storedFilenameByContent: [Data: String] = [:]
        var missing: [String] = []

        for filename in configuration.root.referencedCustomIconFilenames.sorted() {
            guard let data = embeddableIconData(named: filename) else {
                missing.append(filename)
                continue
            }
            let digest = Data(SHA256.hash(data: data))
            if let stored = storedFilenameByContent[digest] {
                aliases[filename] = stored
            } else {
                storedFilenameByContent[digest] = filename
                icons[filename] = data
            }
        }

        let document = ConfigurationDocument(
            configuration: Self.storedForm(of: configuration),
            embeddedIcons: icons.isEmpty ? nil : icons,
            embeddedIconAliases: aliases.isEmpty ? nil : aliases
        )
        let data = try encoder.encode(document)
        try ConfigurationValidator.validateRawDataSize(data, maxBytes: Self.maxBackupBytes(embeddedIconCount: icons.count))
        try atomicWrite(data: data, to: url)
        return ConfigurationExportSummary(
            byteCount: data.count,
            includedIconCount: icons.count + aliases.count,
            storedIconCount: icons.count,
            missingIconFilenames: missing
        )
    }

    /// Icon bytes to embed, bounded by `maxEmbeddedIconBytes`; nil when the file is missing or unusable.
    private func embeddableIconData(named filename: String) -> Data? {
        guard let url = customIconURL(for: filename),
              let size = (try? fileManager.attributesOfItem(atPath: url.path))?[.size] as? Int,
              size <= Self.maxCustomIconBytes,
              let data = try? Data(contentsOf: url) else {
            return nil
        }
        if data.count <= Self.maxEmbeddedIconBytes {
            return data
        }
        return try? Self.normalizedIconPNGData(from: data)
    }

    public func importConfiguration(from url: URL) throws -> OrbitalConfiguration {
        try importConfigurationWithReport(from: url).configuration
    }

    /// Imports a backup: repairs individually invalid values, validates, then restores any embedded custom
    /// icons that are referenced by the configuration and not already present locally.
    public func importConfigurationWithReport(from url: URL) throws -> ConfigurationImportResult {
        // Check the size before reading anything, and map rather than copy the file.
        if let size = (try? fileManager.attributesOfItem(atPath: url.path))?[.size] as? Int,
           size > Self.maxImportBackupBytes {
            throw ConfigurationValidationError.fileTooLarge(bytes: size, maxBytes: Self.maxImportBackupBytes)
        }
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        var (config, notes) = try decodeRepairAndValidate(data: data, maxBytes: Self.maxImportBackupBytes)
        let restored = try restoreEmbeddedIcons(from: data, referencedBy: &config)
        try ConfigurationValidator.validate(config)
        return ConfigurationImportResult(configuration: config, repairNotes: notes, restoredIconFilenames: restored)
    }

    /// Deletes stored custom icon files by name (unsafe names are ignored).
    public func removeCustomIcons(named filenames: Set<String>) {
        for filename in filenames {
            guard let url = customIconURL(for: filename) else { continue }
            try? fileManager.removeItem(at: url)
        }
    }

    /// True for names Orbital generates when importing an icon: `<prefix>-<lowercase UUID>.png`.
    static func isGeneratedIconFilename(_ filename: String) -> Bool {
        guard filename.hasSuffix(".png"), let dash = filename.firstIndex(of: "-") else { return false }
        let prefix = filename[..<dash]
        guard !prefix.isEmpty, prefix.allSatisfy({ $0.isASCII && ($0.isLowercase || $0.isNumber) }) else { return false }
        let uuidPart = filename[filename.index(after: dash)..<filename.index(filename.endIndex, offsetBy: -4)]
        return uuidPart.count == 36 && UUID(uuidString: String(uuidPart)) != nil && uuidPart == uuidPart.lowercased()
    }

    /// Largest recovery backup that is scanned for icon references; if any backup is bigger, nothing is swept.
    static let maxScannedBackupBytes = 2 * ConfigurationValidator.maxImportBytes

    /// Deletes generated icon files that nothing references any more, plus interrupted-write temp files.
    ///
    /// Settings deletes replaced and cancelled icons when its editing session ends, but files can still be left
    /// behind if Orbital quits or crashes while an editor (for example the shortcut sheet, after a site-icon
    /// fetch) holds an icon that was never saved. Without this sweep they would accumulate forever.
    ///
    /// Conservative by design: only `<prefix>-<uuid>.png` names are considered; icons named anywhere in the
    /// recovery backups next to `config.json` are kept so restoring one still finds its icons; files modified
    /// within `minimumAge` are kept; and nothing is deleted if a backup cannot be read.
    /// Call it only when `configuration` is what was actually loaded from disk (not a recovery fallback).
    @discardableResult
    public func removeOrphanedCustomIcons(
        referencedBy configuration: OrbitalConfiguration,
        minimumAge: TimeInterval = 5 * 60,
        now: Date = Date()
    ) -> [String] {
        guard let names = try? fileManager.contentsOfDirectory(atPath: iconsDirectoryURL.path) else { return [] }
        let referenced = configuration.root.referencedCustomIconFilenames

        func isOldEnough(_ name: String) -> Bool {
            let path = iconsDirectoryURL.appendingPathComponent(name, isDirectory: false).path
            guard let attributes = try? fileManager.attributesOfItem(atPath: path),
                  (attributes[.type] as? FileAttributeType) == .typeRegular,
                  let modified = attributes[.modificationDate] as? Date else {
                return false
            }
            return now.timeIntervalSince(modified) >= minimumAge
        }

        var candidates = names.filter { name in
            let isOrphanIcon = Self.isGeneratedIconFilename(name) && !referenced.contains(name)
            let isStaleTempFile = name.hasPrefix(".") && name.contains(".tmp-")
            return (isOrphanIcon || isStaleTempFile) && isOldEnough(name)
        }
        guard !candidates.isEmpty else { return [] }

        // Keep anything a recovery backup still mentions (plain-text match works even for damaged JSON).
        let iconCandidates = candidates.filter { !$0.hasPrefix(".") }
        if !iconCandidates.isEmpty {
            let backupNames = (try? fileManager.contentsOfDirectory(atPath: configDirectory.path)) ?? []
            var mentioned = Set<String>()
            for backupName in backupNames
            where backupName.hasPrefix("config") && backupName.hasSuffix(".json") && backupName != Self.configFilename {
                let url = configDirectory.appendingPathComponent(backupName, isDirectory: false)
                guard let size = (try? fileManager.attributesOfItem(atPath: url.path))?[.size] as? Int,
                      size <= Self.maxScannedBackupBytes,
                      let data = try? Data(contentsOf: url) else {
                    return [] // Unreadable or oversized backup: be safe and delete nothing.
                }
                let text = String(decoding: data, as: UTF8.self)
                for name in iconCandidates where text.contains(name) {
                    mentioned.insert(name)
                }
            }
            candidates.removeAll { mentioned.contains($0) }
        }

        var removed: [String] = []
        for name in candidates.sorted() {
            let url = iconsDirectoryURL.appendingPathComponent(name, isDirectory: false)
            if (try? fileManager.removeItem(at: url)) != nil {
                removed.append(name)
            }
        }
        return removed
    }

    /// Writes the embedded icons the configuration uses (and that are not already here). Filenames stored as
    /// aliases of an identical image are pointed at that single file, so shared icons stay shared on disk.
    private func restoreEmbeddedIcons(from data: Data, referencedBy config: inout OrbitalConfiguration) throws -> [String] {
        guard let document = try? decoder.decode(EmbeddedIconsDocument.self, from: data),
              let embedded = document.embeddedIcons, !embedded.isEmpty else {
            return []
        }
        let aliases = document.embeddedIconAliases ?? [:]
        var restored: [String] = []

        /// Makes sure `filename` exists locally, writing it from the backup if needed.
        func ensurePresent(_ filename: String) throws -> Bool {
            guard let destination = customIconURL(for: filename) else { return false }
            if fileManager.fileExists(atPath: destination.path) { return true }
            guard let rawData = embedded[filename],
                  rawData.count <= Self.maxCustomIconBytes,
                  let png = try? Self.normalizedIconPNGData(from: rawData) else {
                return false
            }
            try ensureDirectoriesExist()
            try atomicWrite(data: png, to: destination)
            restored.append(filename)
            return true
        }

        var remap: [String: String] = [:]
        for filename in config.root.referencedCustomIconFilenames.sorted() {
            if try ensurePresent(filename) { continue }
            if let stored = aliases[filename], stored != filename, try ensurePresent(stored) {
                remap[filename] = stored
            }
        }
        if !remap.isEmpty {
            config.root.remapCustomIconFilenames(remap)
        }
        return restored.sorted()
    }

    /// Imports an untrusted image file, validates size and decodability, scales down to bounded 256×256 PNG,
    /// and saves inside `<configDirectory>/icons/` returning a safe relative filename.
    public func importCustomIcon(from sourceURL: URL, prefix: String = "folder") throws -> String {
        let rawData = try Data(contentsOf: sourceURL)
        return try importCustomIconData(rawData, prefix: prefix)
    }

    /// Validates untrusted image bytes (from a file or a manual site-icon fetch), scales down to bounded 256×256 PNG,
    /// and saves inside `<configDirectory>/icons/` returning a safe relative filename.
    public func importCustomIconData(_ rawData: Data, prefix: String = "shortcut") throws -> String {
        try ensureDirectoriesExist()
        let pngData = try Self.normalizedIconPNGData(from: rawData)
        let safePrefix = prefix.filter { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
        let effectivePrefix = safePrefix.isEmpty ? "icon" : safePrefix.lowercased()
        let filename = "\(effectivePrefix)-\(UUID().uuidString.lowercased()).png"
        let dest = iconsDirectoryURL.appendingPathComponent(filename, isDirectory: false)
        try atomicWrite(data: pngData, to: dest)
        return filename
    }

    /// Largest accepted source image side, in pixels. A 2 MB file can still declare enormous dimensions
    /// (a solid-colour PNG compresses ~1000:1), and drawing it would decode the whole bitmap — gigabytes —
    /// just to shrink it to 256×256. Checked from the image header before anything is decoded.
    public static let maxSourceIconPixelDimension = 8_192
    /// Largest accepted source image area (≈160 MB decoded at most), in pixels.
    public static let maxSourceIconPixelCount = 40_000_000

    /// Validates untrusted image bytes and re-encodes them as an aspect-fit 256×256 PNG.
    static func normalizedIconPNGData(
        from rawData: Data,
        maxPixelDimension: Int = maxSourceIconPixelDimension,
        maxPixelCount: Int = maxSourceIconPixelCount
    ) throws -> Data {
        if rawData.count > Self.maxCustomIconBytes {
            throw ConfigurationStoreError.iconTooLarge(bytes: rawData.count, maxBytes: Self.maxCustomIconBytes)
        }
        func tooLarge(_ width: Int, _ height: Int) -> Bool {
            width > maxPixelDimension || height > maxPixelDimension
                || (width > 0 && height > 0 && width * height > maxPixelCount)
        }
        func tooLargeError(_ width: Int, _ height: Int) -> ConfigurationStoreError {
            .invalidCustomIcon("The image is too large (\(width)×\(height) pixels). Choose an image up to \(maxPixelDimension) pixels on each side.")
        }
        // Check the declared size before NSImage is created, so nothing can start decoding an oversized bitmap.
        for size in headerPixelSizes(of: rawData) where tooLarge(size.width, size.height) {
            throw tooLargeError(size.width, size.height)
        }
        guard let image = NSImage(data: rawData), image.isValid, image.size.width > 0, image.size.height > 0 else {
            throw ConfigurationStoreError.invalidCustomIcon("The selected file is not a valid image.")
        }
        // Formats ImageIO does not parse still report their pixel size through their representations.
        for rep in image.representations where tooLarge(rep.pixelsWide, rep.pixelsHigh) {
            throw tooLargeError(rep.pixelsWide, rep.pixelsHigh)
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

    /// Pixel size of each image in `data` (several for ICNS/ICO/TIFF), read from the file headers with ImageIO
    /// without decoding any pixels. Empty when ImageIO does not recognise the data.
    static func headerPixelSizes(of data: Data, maxImages: Int = 64) -> [(width: Int, height: Int)] {
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, options) else { return [] }
        let count = min(CGImageSourceGetCount(source), maxImages)
        var sizes: [(width: Int, height: Int)] = []
        for index in 0..<count {
            guard let properties = CGImageSourceCopyPropertiesAtIndex(source, index, options) as? [CFString: Any] else {
                continue
            }
            let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue ?? 0
            let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue ?? 0
            sizes.append((width, height))
        }
        return sizes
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
        try ConfigurationValidator.validateSchemaVersion(config)
        var migrated = config
        // Files record the oldest schema able to read them; in memory a configuration is always current.
        migrated.schemaVersion = OrbitalConfiguration.currentSchemaVersion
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

extension ConfigurationStore {
    /// Rejects files from a newer schema *before* decoding the rest, so a newer file is recognised as newer
    /// (and protected) even when it contains item types this version cannot decode.
    fileprivate func rejectNewerSchema(in data: Data) throws {
        guard let probe = try? decoder.decode(SchemaProbe.self, from: data),
              let version = probe.schemaVersion,
              version > OrbitalConfiguration.currentSchemaVersion else {
            return
        }
        throw ConfigurationValidationError.unsupportedSchemaVersion(version)
    }
}

/// The two top-level fields read before anything else.
private struct SchemaProbe: Decodable {
    let schemaVersion: Int?
    let savedByOrbitalVersion: String?
}

/// File layout for `config.json` and backups: the configuration's own top-level keys, the Orbital version that
/// wrote it, and (backups only) the embedded icons. Older Orbital builds ignore the extra keys.
private struct ConfigurationDocument: Encodable {
    let configuration: OrbitalConfiguration
    var embeddedIcons: [String: Data]?
    var embeddedIconAliases: [String: String]?

    private enum ExtraKeys: String, CodingKey {
        case savedByOrbitalVersion
        case embeddedIcons
        case embeddedIconAliases
    }

    func encode(to encoder: Encoder) throws {
        try configuration.encode(to: encoder)
        var container = encoder.container(keyedBy: ExtraKeys.self)
        try container.encode(OrbitalVersion.current, forKey: .savedByOrbitalVersion)
        try container.encodeIfPresent(embeddedIcons, forKey: .embeddedIcons)
        try container.encodeIfPresent(embeddedIconAliases, forKey: .embeddedIconAliases)
    }
}

private struct EmbeddedIconsDocument: Decodable {
    let embeddedIcons: [String: Data]?
    let embeddedIconAliases: [String: String]?
}
