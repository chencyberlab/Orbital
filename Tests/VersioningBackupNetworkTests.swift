import AppKit
import Foundation

/// App version source of truth, configuration format versioning (oldest-reader schema, newer-config protection),
/// large backups (dedupe, derived size limits), and network-volume shortcuts that never block the caller.
@MainActor
func runVersioningBackupNetworkTests() async {
    let runner = TestRunner.shared

    let baseTmp = ProcessInfo.processInfo.environment["ORBITAL_TEST_TMPDIR"]
        ?? FileManager.default.temporaryDirectory.path

    func makeTempDir(_ label: String) -> URL {
        let dir = URL(fileURLWithPath: baseTmp, isDirectory: true)
            .appendingPathComponent("vbn-\(label)-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    func makeModel(_ store: ConfigurationStore) -> (OrbitalAppModel, HotkeyManager) {
        let appService = ApplicationService()
        let shortcutService = ShortcutService()
        let hotkeys = HotkeyManager()
        let model = OrbitalAppModel(
            loadReport: store.load(),
            configStore: store,
            hotkeyManager: hotkeys,
            loginItemService: LoginItemService(),
            applicationService: appService,
            shortcutService: shortcutService,
            iconCache: IconCache(applicationService: appService, configStore: store, shortcutService: shortcutService),
            layoutEngine: RingLayoutEngine()
        )
        model.undoManager.groupsByEvent = false
        return (model, hotkeys)
    }

    func savedJSON(_ store: ConfigurationStore) -> [String: Any] {
        guard let data = try? Data(contentsOf: store.configFileURL),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [:] }
        return object
    }

    /// A 256×256 PNG of random noise: the largest a normalized Orbital icon can be.
    func makeNoisePNG() -> Data {
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 256, pixelsHigh: 256,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        )!
        if let pixels = rep.bitmapData {
            for index in 0..<(rep.bytesPerRow * 256) {
                pixels[index] = UInt8.random(in: 0...255)
            }
        }
        return rep.representation(using: .png, properties: [:])!
    }

    final class ProbeLog: @unchecked Sendable {
        private let lock = NSLock()
        private var paths: [String] = []
        func record(_ path: String) { lock.lock(); paths.append(path); lock.unlock() }
        var all: [String] { lock.lock(); defer { lock.unlock() }; return paths }
    }

    func waitUntil(_ timeout: TimeInterval, _ condition: () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return condition()
    }

    await runner.suiteAsync("Versioning, Large Backups & Network Volumes") {
        runner.test("the VERSION file is the single source of the app version") {
            let pattern = #"^[0-9]+\.[0-9]+\.[0-9]+$"#
            assertTrue(OrbitalVersion.current.range(of: pattern, options: .regularExpression) != nil, "Got \(OrbitalVersion.current)")
            if let path = ProcessInfo.processInfo.environment["ORBITAL_VERSION_FILE"] {
                let fileVersion = (try? String(contentsOfFile: path, encoding: .utf8))?
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                assertEqual(fileVersion, OrbitalVersion.current, "Compiled version must match VERSION")
            } else {
                TestRunner.shared.recordFailure("build.sh should pass ORBITAL_VERSION_FILE to the tests")
            }

            let store = ConfigurationStore(configDirectory: makeTempDir("version-stamp"))
            try store.save(ConfigurationStore.makeStarterConfiguration())
            assertEqual(savedJSON(store)["savedByOrbitalVersion"] as? String, OrbitalVersion.current)
        }

        runner.test("configurations are written with the oldest schema that can read them") {
            let store = ConfigurationStore(configDirectory: makeTempDir("min-schema"))
            var config = ConfigurationStore.makeStarterConfiguration()
            assertEqual(config.schemaVersion, OrbitalConfiguration.currentSchemaVersion)

            try store.save(config)
            assertEqual(savedJSON(store)["schemaVersion"] as? Int, 1, "No shortcuts: Orbital 0.1.0 can still read it")
            assertEqual(store.load().configuration, config, "In memory a configuration is always current")

            guard let folderIndex = config.root.rings[0].items.firstIndex(where: \.isFolder),
                  case .folder(var folder) = config.root.rings[0].items[folderIndex].kind else {
                TestRunner.shared.recordFailure("Starter configuration should contain a folder")
                return
            }
            folder.rings[0].items.append(.shortcut(name: "Docs", targetKind: .url, target: "https://example.com"))
            config.root.rings[0].items[folderIndex].kind = .folder(folder)
            try store.save(config)
            assertEqual(savedJSON(store)["schemaVersion"] as? Int, 2, "A nested shortcut needs schema 2")
            let reloaded = store.load()
            assertFalse(reloaded.recoveredFromCorruption)
            assertEqual(reloaded.configuration, config)

            // Files written by pre-release 0.1.1 builds (schema 1 with shortcuts) still load.
            var legacy = config
            legacy.schemaVersion = 1
            try JSONEncoder().encode(legacy).write(to: store.configFileURL)
            let legacyReport = store.load()
            assertFalse(legacyReport.recoveredFromCorruption)
            assertTrue(legacyReport.configuration.root.containsShortcuts)

            // Nonsense versions are still rejected.
            legacy.schemaVersion = 0
            try JSONEncoder().encode(legacy).write(to: store.configFileURL)
            assertTrue(store.load().recoveredFromCorruption)
        }

        runner.test("a newer configuration is recognised before decoding, kept untouched, and replaced only on request") {
            let store = ConfigurationStore(configDirectory: makeTempDir("newer-protect"))
            try store.ensureDirectoriesExist()
            // A future file using an item type this build doesn't know: 0.1.0 would call this "corrupted".
            let futureJSON = Data("""
            {
              "schemaVersion": \(OrbitalConfiguration.currentSchemaVersion + 1),
              "savedByOrbitalVersion": "9.0.0",
              "root": { "id": "\(UUID().uuidString)", "name": "Root",
                        "rings": [{ "id": "\(UUID().uuidString)", "name": "Inner",
                                    "items": [{ "id": "\(UUID().uuidString)", "type": "hologram", "name": "Future" }] }] }
            }
            """.utf8)
            try futureJSON.write(to: store.configFileURL)

            let (model, hotkeys) = makeModel(store)
            defer { hotkeys.unregisterAll() }
            assertTrue(model.loadReport.savedByNewerVersion, "Detected as newer, not corrupted")
            assertEqual(model.loadReport.newerVersionName, "9.0.0")
            assertTrue(store.isProtectingNewerConfiguration)
            let leftovers = (try? FileManager.default.contentsOfDirectory(atPath: store.configDirectory.path)) ?? []
            assertFalse(leftovers.contains { $0.hasPrefix("config.corrupted") }, "Nothing moved aside: \(leftovers)")

            // Edits are refused with a clear message, and the newer file is not overwritten.
            assertFalse(model.mutateConfiguration(actionName: "Rename") { $0.root.name = "Changed" })
            assertTrue(model.lastErrorMessage?.contains("Orbital 9.0.0") == true, "Got: \(model.lastErrorMessage ?? "nil")")
            assertEqual(try Data(contentsOf: store.configFileURL), futureJSON)

            // An explicit Reset replaces it, keeping a copy first.
            model.resetToStarterConfiguration()
            assertEqual(model.lastErrorMessage, nil)
            assertFalse(store.isProtectingNewerConfiguration)
            let names = (try? FileManager.default.contentsOfDirectory(atPath: store.configDirectory.path)) ?? []
            guard let copyName = names.first(where: { $0.hasPrefix("config.newer-version-") }) else {
                TestRunner.shared.recordFailure("Expected a copy of the newer configuration, found \(names)")
                return
            }
            assertEqual(try Data(contentsOf: store.configDirectory.appendingPathComponent(copyName)), futureJSON)
            assertFalse(store.load().recoveredFromCorruption, "config.json now belongs to this version")
        }

        runner.test("saving refuses a configuration too large to load again") {
            let store = ConfigurationStore(configDirectory: makeTempDir("too-large"))
            let starter = ConfigurationStore.makeStarterConfiguration()
            try store.save(starter)
            let before = try Data(contentsOf: store.configFileURL)

            var huge = starter
            huge.root.rings[0].items.append(.shortcut(
                name: String(repeating: "x", count: ConfigurationValidator.maxImportBytes + 1),
                targetKind: .url,
                target: "https://example.com"
            ))
            do {
                try store.save(huge)
                TestRunner.shared.recordFailure("An oversized configuration must not be written")
            } catch let error as ConfigurationStoreError {
                guard case .configurationTooLarge = error else {
                    TestRunner.shared.recordFailure("Wrong error: \(error)")
                    return
                }
            }
            assertEqual(try Data(contentsOf: store.configFileURL), before, "The previous file is kept")
        }

        runner.test("large backups export and restore: no fixed cap, identical icons stored once and shared") {
            let store = ConfigurationStore(configDirectory: makeTempDir("big-export"))
            // Worst-case normalized icon still fits the per-icon budget the limits are derived from.
            let worst = try ConfigurationStore.normalizedIconPNGData(from: makeNoisePNG())
            assertTrue(worst.count <= ConfigurationStore.maxEmbeddedIconBytes, "Noise icon is \(worst.count) bytes")

            var items: [OrbitalItem] = []
            for index in 0..<100 {
                let icon = try store.importCustomIconData(makeNoisePNG(), prefix: "shortcut")
                items.append(.shortcut(name: "Site \(index)", targetKind: .url, target: "https://s\(index).example.com", customIconFilename: icon))
            }
            // 30 shortcuts whose icons are byte-identical files (e.g. the same site icon fetched repeatedly).
            let sharedPNG = try ConfigurationStore.normalizedIconPNGData(from: makeNoisePNG())
            var sharedNames: [String] = []
            for index in 0..<30 {
                let name = "shortcut-\(UUID().uuidString.lowercased()).png"
                try sharedPNG.write(to: store.iconsDirectoryURL.appendingPathComponent(name))
                sharedNames.append(name)
                items.append(.shortcut(name: "Mirror \(index)", targetKind: .url, target: "https://m\(index).example.com", customIconFilename: name))
            }
            let missingName = "shortcut-\(UUID().uuidString.lowercased()).png"
            items.append(.shortcut(name: "Lost", targetKind: .url, target: "https://lost.example.com", customIconFilename: missingName))

            var config = ConfigurationStore.makeStarterConfiguration()
            config.root.rings.append(OrbitalRing(name: "Icons", items: items))

            let backupURL = makeTempDir("big-export-out").appendingPathComponent("backup.json")
            let summary = try store.exportConfiguration(config, to: backupURL)
            assertTrue(summary.byteCount > 24 * 1024 * 1024, "This backup (\(summary.byteCount) bytes) was over the old 24 MB cap")
            assertEqual(summary.storedIconCount, 101, "100 unique icons + 1 shared image")
            assertEqual(summary.includedIconCount, 130)
            assertEqual(summary.missingIconFilenames, [missingName])

            let fresh = ConfigurationStore(configDirectory: makeTempDir("big-import"))
            let result = try fresh.importConfigurationWithReport(from: backupURL)
            assertEqual(result.restoredIconFilenames.count, 101)
            let restoredItems = result.configuration.root.rings.last?.items ?? []
            for item in restoredItems where item.displayName != "Lost" {
                guard let name = item.shortcutReference?.customIconFilename, let url = fresh.customIconURL(for: name),
                      FileManager.default.fileExists(atPath: url.path) else {
                    TestRunner.shared.recordFailure("\(item.displayName) lost its icon")
                    continue
                }
            }
            let mirrorIcons = Set(restoredItems.filter { $0.displayName.hasPrefix("Mirror") }.compactMap(\.shortcutReference?.customIconFilename))
            assertEqual(mirrorIcons.count, 1, "Shared icons are restored as one shared file")
            let filesOnDisk = (try? FileManager.default.contentsOfDirectory(atPath: fresh.iconsDirectoryURL.path))?.filter { !$0.hasPrefix(".") } ?? []
            assertEqual(filesOnDisk.count, 101)
        }

        runner.test("import checks a backup's size before reading it") {
            let store = ConfigurationStore(configDirectory: makeTempDir("import-cap"))
            let url = makeTempDir("import-cap-file").appendingPathComponent("enormous.json")
            FileManager.default.createFile(atPath: url.path, contents: nil)
            let handle = try FileHandle(forWritingTo: url)
            try handle.truncate(atOffset: UInt64(ConfigurationStore.maxImportBackupBytes + 1)) // sparse: no real disk use
            try handle.close()
            assertThrows(ConfigurationValidationError.self) {
                _ = try store.importConfigurationWithReport(from: url)
            }
            try? FileManager.default.removeItem(at: url)
        }

        runner.test("volume lookup picks the most specific mount without touching the file system") {
            let mounts = [
                VolumeInfo.Mount(path: "/", isSlow: false),
                VolumeInfo.Mount(path: "/Volumes/NAS", isSlow: true),
                VolumeInfo.Mount(path: "/Volumes/NAS2", isSlow: false)
            ]
            assertEqual(VolumeInfo.mount(containing: "/Volumes/NAS/Projects/a.txt", in: mounts)?.path, "/Volumes/NAS")
            assertEqual(VolumeInfo.mount(containing: "/Volumes/NAS", in: mounts)?.isSlow, true)
            assertEqual(VolumeInfo.mount(containing: "/Volumes/NAS2/x", in: mounts)?.path, "/Volumes/NAS2")
            assertEqual(VolumeInfo.mount(containing: "/Volumes/NASX/x", in: mounts)?.path, "/", "Prefix must end at a path separator")

            // The real mount table: the home folder and the boot volume are local.
            assertFalse(VolumeInfo.isOnSlowVolume(NSHomeDirectory()))
            assertFalse(VolumeInfo.isOnSlowVolume("/"))
            assertTrue(VolumeInfo.mountPoint(containing: NSHomeDirectory()) != nil)
        }

        await runner.testAsync("file shortcuts on a network volume never block: checked in the background, one at a time") {
            let gate = DispatchSemaphore(value: 0)
            let log = ProbeLog()
            let service = ShortcutService(
                isOnSlowVolume: { $0.hasPrefix("/Volumes/OrbitalTestNAS") },
                probe: { path in
                    log.record(path)
                    gate.wait() // a server that does not answer
                    return (exists: false, isDirectory: false)
                }
            )
            var statusChanges = 0
            service.onSlowPathStatusChanged = { statusChanges += 1 }

            let projects = ShortcutReference(name: "Projects", targetKind: .filePath, target: "/Volumes/OrbitalTestNAS/Projects")
            let report = ShortcutReference(name: "Report", targetKind: .filePath, target: "/Volumes/OrbitalTestNAS/report.pdf")

            let started = Date()
            let first = service.resolve(projects)
            let second = service.resolve(report)
            let cache = IconCache(applicationService: ApplicationService(), configStore: ConfigurationStore(configDirectory: makeTempDir("nas")), shortcutService: service)
            let icon = cache.shortcutIcon(for: report)
            let elapsed = Date().timeIntervalSince(started)
            assertTrue(elapsed < 0.5, "Resolving and drawing must not wait for the server (took \(elapsed) s)")
            assertTrue(icon.isValid)
            guard case .availableFile(_, let projectsIsDirectory) = first, case .availableFile(_, let reportIsDirectory) = second else {
                TestRunner.shared.recordFailure("Unchecked network paths are assumed present, got \(first) / \(second)")
                gate.signal(); gate.signal()
                return
            }
            assertTrue(projectsIsDirectory, "No extension: treated as a folder")
            assertFalse(reportIsDirectory)

            assertTrue(await waitUntil(2) { log.all.count == 1 })
            _ = service.resolve(projects)
            try? await Task.sleep(for: .milliseconds(100))
            assertEqual(log.all.count, 1, "Only one check per volume at a time, so a dead server ties up one thread")

            gate.signal()
            assertTrue(await waitUntil(2) { log.all.count == 2 }, "The queued path is checked next")
            // Let the "server" answer whatever is still queued. How many checks that is depends on whether the
            // background check had already picked up the first path when the second request arrived (3 or 4),
            // so keep answering until the volume goes idle instead of counting.
            let drained = await waitUntil(2) {
                gate.signal()
                return service.waitForSlowPathChecksForTesting(timeout: 0)
            }
            assertTrue(drained, "All queued checks finish once the server answers")
            assertTrue(log.all.count <= 4, "Each queued path is checked at most twice, got \(log.all)")

            guard case .missing(let reason) = service.resolve(projects) else {
                TestRunner.shared.recordFailure("After the check, a missing network path reports missing")
                gate.signal()
                return
            }
            assertTrue(reason.contains("network drive"), "Got: \(reason)")
            assertTrue(await waitUntil(1) { statusChanges > 0 }, "Settings is told the status changed")
            // Let any probe scheduled by the last resolve finish.
            gate.signal()
            _ = service.waitForSlowPathChecksForTesting(timeout: 2)
        }

        await runner.testAsync("launching a network shortcut known to be missing fails without touching the network") {
            let service = ShortcutService(
                isOnSlowVolume: { $0.hasPrefix("/Volumes/OrbitalTestNAS") },
                probe: { _ in (exists: false, isDirectory: false) }
            )
            let ref = ShortcutReference(name: "Gone", targetKind: .filePath, target: "/Volumes/OrbitalTestNAS/gone.txt")
            _ = service.resolve(ref)
            assertTrue(await waitUntil(2) { service.waitForSlowPathChecksForTesting(timeout: 0) })
            var received: Result<URL, ShortcutLaunchError>?
            service.launch(ref) { received = $0 }
            guard case .failure(.targetMissing)? = received else {
                TestRunner.shared.recordFailure("Expected .targetMissing, got \(String(describing: received))")
                return
            }
        }
    }
}
