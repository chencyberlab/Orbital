import AppKit
import Foundation

public struct ConfigurationLoadReport: Equatable, Sendable {
    public let configuration: OrbitalConfiguration
    public let recoveredFromCorruption: Bool
    public let corruptedBackupPath: String?
    public let errorMessage: String?
    public let createdDefault: Bool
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
            let config = try decodeAndValidate(data: data)
            return ConfigurationLoadReport(
                configuration: config,
                recoveredFromCorruption: false,
                corruptedBackupPath: nil,
                errorMessage: nil,
                createdDefault: false
            )
        } catch {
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

    public func decodeAndValidate(data: Data) throws -> OrbitalConfiguration {
        try ConfigurationValidator.validateRawDataSize(data)
        var config = try decoder.decode(OrbitalConfiguration.self, from: data)
        config = try migrateIfNeeded(config)
        try ConfigurationValidator.validate(config)
        return config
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

    public func exportConfiguration(_ configuration: OrbitalConfiguration, to url: URL) throws {
        let data = try encode(configuration)
        try atomicWrite(data: data, to: url)
    }

    public func importConfiguration(from url: URL) throws -> OrbitalConfiguration {
        let data = try Data(contentsOf: url)
        return try decodeAndValidate(data: data)
    }

    /// Imports an untrusted image file, validates size and decodability, scales down to bounded 256×256 PNG,
    /// and saves inside `<configDirectory>/icons/` returning a safe relative filename.
    public func importCustomIcon(from sourceURL: URL) throws -> String {
        try ensureDirectoriesExist()
        let rawData = try Data(contentsOf: sourceURL)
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

        let filename = "folder-\(UUID().uuidString.lowercased()).png"
        let dest = iconsDirectoryURL.appendingPathComponent(filename, isDirectory: false)
        try atomicWrite(data: pngData, to: dest)
        return filename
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
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withFullDate, .withTime, .withDashSeparatorInDate]
        let stamp = formatter.string(from: Date()).replacingOccurrences(of: ":", with: "")
        let backupName = "config.corrupted-\(stamp)-\(UUID().uuidString.prefix(6)).json"
        let backupURL = configDirectory.appendingPathComponent(backupName, isDirectory: false)
        do {
            try fileManager.moveItem(at: configFileURL, to: backupURL)
            return backupURL.path
        } catch {
            return nil
        }
    }
}
