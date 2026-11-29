import AppKit
import Foundation

@MainActor
func runConfigurationStoreTests() {
    let runner = TestRunner.shared

    let baseTmp = ProcessInfo.processInfo.environment["ORBITAL_TEST_TMPDIR"]
        ?? FileManager.default.temporaryDirectory.path

    func makeTempDir(_ label: String) -> URL {
        let dir = URL(fileURLWithPath: baseTmp, isDirectory: true)
            .appendingPathComponent("cfg-\(label)-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    runner.suite("ConfigurationStore & Validation") {
        runner.test("directory resolution prioritizes CLI flag over env var over Application Support") {
            let cliDir = ConfigurationStore.resolveDefaultConfigDirectory(
                arguments: ["Orbital", "--config-dir", "/tmp/orbital-cli"],
                environment: ["ORBITAL_CONFIG_DIR": "/tmp/orbital-env"]
            )
            assertEqual(cliDir.path, "/tmp/orbital-cli")

            let envDir = ConfigurationStore.resolveDefaultConfigDirectory(
                arguments: ["Orbital"],
                environment: ["ORBITAL_CONFIG_DIR": "/tmp/orbital-env"]
            )
            assertEqual(envDir.path, "/tmp/orbital-env")

            let defaultDir = ConfigurationStore.resolveDefaultConfigDirectory(
                arguments: ["Orbital"],
                environment: [:]
            )
            assertTrue(defaultDir.path.hasSuffix("/Library/Application Support/Orbital"))
        }

        runner.test("first load creates starter config and atomic save/load round-trips all fields") {
            let dir = makeTempDir("roundtrip")
            let store = ConfigurationStore(configDirectory: dir)

            let firstReport = store.load()
            assertTrue(firstReport.createdDefault)
            assertFalse(firstReport.recoveredFromCorruption)
            assertTrue(FileManager.default.fileExists(atPath: store.configFileURL.path))

            var custom = firstReport.configuration
            custom.appearance.iconSize = 60
            custom.appearance.theme = .dark
            custom.behavior.openingPosition = .displayCenter
            custom.hotkey = HotkeyConfiguration(keyCode: 31, modifiers: [.command, .option]) // Cmd+Opt+O
            custom.root.rings.append(
                OrbitalRing(
                    name: "Outer Ring",
                    items: [.application(name: "Calculator", bundleIdentifier: "com.apple.calculator", path: "/System/Applications/Calculator.app")],
                    iconSizeOverride: 44,
                    radiusOverride: 210,
                    startingAngleDegreesOverride: 45
                )
            )

            try store.save(custom)
            let reloaded = store.load()
            assertFalse(reloaded.createdDefault)
            assertFalse(reloaded.recoveredFromCorruption)
            assertEqual(reloaded.configuration, custom)
        }

        runner.test("corrupted config.json is preserved for recovery and never silently overwritten") {
            let dir = makeTempDir("corrupt")
            let store = ConfigurationStore(configDirectory: dir)
            let brokenPayload = "{ not valid json !!!"
            try brokenPayload.data(using: .utf8)!.write(to: store.configFileURL)

            let report = store.load()
            assertTrue(report.recoveredFromCorruption)
            assertTrue(report.corruptedBackupPath != nil)
            if let backupPath = report.corruptedBackupPath {
                assertTrue(backupPath.hasPrefix(dir.path), "Backup must stay inside config directory")
                let preserved = try String(contentsOfFile: backupPath, encoding: .utf8)
                assertEqual(preserved, brokenPayload)
            }
            // Active config.json is now valid JSON
            let secondLoad = store.load()
            assertFalse(secondLoad.recoveredFromCorruption)
        }

        runner.test("validator rejects bad schema, invalid hotkey, out-of-range values, duplicate IDs, path traversal, and oversized imports") {
            let valid = ConfigurationStore.makeStarterConfiguration()
            try ConfigurationValidator.validate(valid)

            var badVersion = valid
            badVersion.schemaVersion = 99
            assertThrows(ConfigurationValidationError.self) { try ConfigurationValidator.validate(badVersion) }

            var badHotkey = valid
            badHotkey.hotkey = HotkeyConfiguration(keyCode: 49, modifiers: [])
            assertThrows(ConfigurationValidationError.self) { try ConfigurationValidator.validate(badHotkey) }

            var badOpacity = valid
            badOpacity.appearance.opacity = 1.8
            assertThrows(ConfigurationValidationError.self) { try ConfigurationValidator.validate(badOpacity) }

            var dupItem = valid
            let fixedID = UUID()
            dupItem.root.rings[0].items = [
                .application(id: fixedID, name: "A", bundleIdentifier: nil, path: "/Applications/A.app"),
                .application(id: fixedID, name: "B", bundleIdentifier: nil, path: "/Applications/B.app")
            ]
            assertThrows(ConfigurationValidationError.self) { try ConfigurationValidator.validate(dupItem) }

            var traversalIcon = valid
            traversalIcon.root.customIconFilename = "../secret.png"
            assertThrows(ConfigurationValidationError.self) { try ConfigurationValidator.validate(traversalIcon) }

            var relPath = valid
            relPath.root.rings[0].items = [.application(name: "Bad", bundleIdentifier: nil, path: "relative/App.app")]
            assertThrows(ConfigurationValidationError.self) { try ConfigurationValidator.validate(relPath) }

            // Oversized raw import rejected before decoding
            let oversized = Data(repeating: 0x20, count: ConfigurationValidator.maxImportBytes + 64)
            assertThrows(ConfigurationValidationError.self) { try ConfigurationValidator.validateRawDataSize(oversized) }
        }

        runner.test("export and import validate before replacing configuration") {
            let dir = makeTempDir("exportimport")
            let store = ConfigurationStore(configDirectory: dir)
            let original = ConfigurationStore.makeStarterConfiguration()
            let exportURL = dir.appendingPathComponent("backup.json")

            try store.exportConfiguration(original, to: exportURL)
            let imported = try store.importConfiguration(from: exportURL)
            assertEqual(imported, original)

            let invalidURL = dir.appendingPathComponent("invalid-import.json")
            try "{\"schemaVersion\": 999}".data(using: .utf8)!.write(to: invalidURL)
            assertThrows(Error.self) {
                _ = try store.importConfiguration(from: invalidURL)
            }
        }

        runner.test("custom folder icon import normalizes valid images and rejects invalid files") {
            let dir = makeTempDir("icons")
            let store = ConfigurationStore(configDirectory: dir)

            // Create a tiny valid PNG image
            let rep = NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: 64, pixelsHigh: 32,
                bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
            )!
            let pngData = rep.representation(using: .png, properties: [:])!
            let srcImage = dir.appendingPathComponent("sample.png")
            try pngData.write(to: srcImage)

            let filename = try store.importCustomIcon(from: srcImage)
            assertTrue(ConfigurationValidator.isSafeIconFilename(filename))
            let storedURL = store.customIconURL(for: filename)
            assertTrue(storedURL != nil && FileManager.default.fileExists(atPath: storedURL!.path))

            // Non-image file is rejected cleanly
            let badFile = dir.appendingPathComponent("not-an-image.png")
            try "hello world".data(using: .utf8)!.write(to: badFile)
            assertThrows(ConfigurationStoreError.self) {
                _ = try store.importCustomIcon(from: badFile)
            }
        }
    }
}
