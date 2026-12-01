import AppKit
import Carbon
import Foundation

@MainActor
func runSettingsModelTests() async {
    let runner = TestRunner.shared

    let baseTmp = ProcessInfo.processInfo.environment["ORBITAL_TEST_TMPDIR"]
        ?? FileManager.default.temporaryDirectory.path

    func makeTempDir(_ label: String) -> URL {
        let dir = URL(fileURLWithPath: baseTmp, isDirectory: true)
            .appendingPathComponent("model-\(label)-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    func makeModel(_ label: String) -> (model: OrbitalAppModel, store: ConfigurationStore, hotkeys: HotkeyManager) {
        let store = ConfigurationStore(configDirectory: makeTempDir(label))
        let report = store.load()
        let appService = ApplicationService()
        let hotkeys = HotkeyManager()
        let model = OrbitalAppModel(
            loadReport: report,
            configStore: store,
            hotkeyManager: hotkeys,
            loginItemService: LoginItemService(),
            applicationService: appService,
            iconCache: IconCache(applicationService: appService, configStore: store),
            layoutEngine: RingLayoutEngine()
        )
        return (model, store, hotkeys)
    }

    func writeSamplePNG(in dir: URL, name: String) throws -> URL {
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 32, pixelsHigh: 32,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        )!
        let url = dir.appendingPathComponent(name)
        try rep.representation(using: .png, properties: [:])!.write(to: url)
        return url
    }

    func iconExists(_ store: ConfigurationStore, _ filename: String?) -> Bool {
        guard let filename, let url = store.customIconURL(for: filename) else { return false }
        return FileManager.default.fileExists(atPath: url.path)
    }

    // Hyper-modifier F-key combos are effectively never reserved by the system or other apps.
    let comboA = HotkeyConfiguration(keyCode: UInt32(kVK_F10), modifiers: [.control, .option, .shift, .command])
    let comboB = HotkeyConfiguration(keyCode: UInt32(kVK_F11), modifiers: [.control, .option, .shift, .command])

    await runner.suiteAsync("Settings Model, Shortcut Safety & Config Recovery") {
        runner.test("⇧-only shortcuts on typing keys are rejected; ⇧+F-key and other modifiers are allowed") {
            let shiftA = HotkeyConfiguration(keyCode: UInt32(kVK_ANSI_A), modifiers: [.shift])
            let shiftSpace = HotkeyConfiguration(keyCode: UInt32(kVK_Space), modifiers: [.shift])
            let shiftF5 = HotkeyConfiguration(keyCode: UInt32(kVK_F5), modifiers: [.shift])
            let controlA = HotkeyConfiguration(keyCode: UInt32(kVK_ANSI_A), modifiers: [.control])
            let optionA = HotkeyConfiguration(keyCode: UInt32(kVK_ANSI_A), modifiers: [.option])
            let commandOptionA = HotkeyConfiguration(keyCode: UInt32(kVK_ANSI_A), modifiers: [.command, .option])

            assertFalse(shiftA.isValid, "⇧A would swallow every capital A")
            assertFalse(shiftSpace.isValid)
            assertTrue(shiftF5.isValid)
            assertTrue(controlA.isValid)
            assertTrue(optionA.isValid)
            assertTrue(optionA.mayBlockOptionCharacters)
            assertFalse(commandOptionA.mayBlockOptionCharacters)
            assertTrue(shiftA.validationFailureReason?.contains("⇧") == true)

            let manager = HotkeyManager()
            if case .success = manager.register(shiftA) {
                TestRunner.shared.recordFailure("HotkeyManager must refuse ⇧A")
            }
            manager.unregisterAll()
        }

        runner.test("HotkeyManager keeps the previous shortcut when the new one is already taken") {
            let blocker = HotkeyManager()
            let subject = HotkeyManager()
            defer {
                blocker.unregisterAll()
                subject.unregisterAll()
            }
            guard case .success = blocker.register(comboB), case .success = subject.register(comboA) else {
                TestRunner.shared.recordFailure("Fixture shortcuts should register")
                return
            }
            let result = subject.register(comboB)
            if case .failure(.osRegistrationFailed(let status, _)) = result {
                assertEqual(status, OSStatus(eventHotKeyExistsErr))
            } else {
                TestRunner.shared.recordFailure("Expected eventHotKeyExistsErr, got \(result)")
            }
            assertEqual(subject.currentHotkey, comboA)
            assertEqual(subject.status, .registered(comboA))
        }

        runner.test("importing a config whose shortcut conflicts keeps the saved and active shortcut identical") {
            let (model, store, hotkeys) = makeModel("import-conflict")
            let blocker = HotkeyManager()
            defer {
                blocker.unregisterAll()
                hotkeys.unregisterAll()
            }
            assertTrue(model.updateHotkey(comboA), "Fixture shortcut A should register and save")
            guard case .success = blocker.register(comboB) else {
                TestRunner.shared.recordFailure("Blocker shortcut should register")
                return
            }

            var incoming = ConfigurationStore.makeStarterConfiguration()
            incoming.hotkey = comboB
            incoming.appearance.iconSize = 64
            let backupURL = store.configDirectory.appendingPathComponent("conflicting-backup.json")
            try store.exportConfiguration(incoming, to: backupURL)

            assertTrue(model.importConfiguration(from: backupURL), "Import itself should succeed")
            assertEqual(model.configuration.appearance.iconSize, 64, "Imported content applied")
            assertEqual(model.configuration.hotkey, comboA, "Saved shortcut must match the still-active one")
            assertEqual(hotkeys.currentHotkey, comboA)
            assertEqual(store.load().configuration.hotkey, comboA, "On-disk shortcut must match the active one")
            assertTrue(model.lastErrorMessage?.contains("shortcut") == true, "User is told the shortcut was not applied")

            // The menu reflects real registration state, including failures.
            let ok = StatusBarController.shortcutMenuPresentation(for: .registered(comboA))
            assertEqual(ok.openTitle, "Open Orbital (\(comboA.displayString))")
            assertEqual(ok.warningTitle, nil)
            let failed = StatusBarController.shortcutMenuPresentation(for: .failed(hotkey: comboB, message: "taken"))
            assertEqual(failed.openTitle, "Open Orbital")
            assertTrue(failed.warningTitle?.contains(comboB.displayString) == true)
        }

        runner.test("coalesced slider edits update memory immediately but save and notify once") {
            let (model, store, hotkeys) = makeModel("coalesce")
            defer { hotkeys.unregisterAll() }
            var commits = 0
            model.onConfigurationCommitted = { _ in commits += 1 }
            let original = model.configuration.appearance.iconSize

            for size in stride(from: 50.0, through: 70.0, by: 1.0) {
                model.mutateConfiguration(coalescing: true) { $0.appearance.iconSize = size }
            }
            assertEqual(model.configuration.appearance.iconSize, 70, "Preview sees the latest value")
            assertEqual(commits, 0, "No launcher refresh per slider tick")
            assertTrue(model.hasPendingChanges)
            assertEqual(store.load().configuration.appearance.iconSize, original, "No disk write per slider tick")

            model.flushPendingChanges()
            assertEqual(commits, 1)
            assertFalse(model.hasPendingChanges)
            assertEqual(store.load().configuration.appearance.iconSize, 70)

            // An immediate edit after coalesced ones commits both in a single save.
            model.mutateConfiguration(coalescing: true) { $0.appearance.ringSpacing = 30 }
            model.mutateConfiguration { $0.behavior.showTooltips = false }
            assertEqual(commits, 2)
            assertFalse(model.hasPendingChanges)
            let saved = store.load().configuration
            assertEqual(saved.appearance.ringSpacing, 30)
            assertEqual(saved.behavior.showTooltips, false)
        }

        await runner.testAsync("coalesced edits are saved automatically after input pauses") {
            let (model, store, hotkeys) = makeModel("coalesce-auto")
            defer { hotkeys.unregisterAll() }
            var commits = 0
            model.onConfigurationCommitted = { _ in commits += 1 }
            model.mutateConfiguration(coalescing: true) { $0.appearance.hoverScale = 1.15 }
            try await Task.sleep(for: OrbitalAppModel.coalescedCommitDelay + .milliseconds(400))
            assertEqual(commits, 1)
            assertFalse(model.hasPendingChanges)
            assertEqual(store.load().configuration.appearance.hoverScale, 1.15)
        }

        runner.test("replaced or deleted folder icons survive for Undo and are deleted when the editing session ends") {
            let (model, store, hotkeys) = makeModel("icon-gc")
            defer { hotkeys.unregisterAll() }
            model.undoManager.groupsByEvent = false
            let rootID = model.configuration.root.id
            let ringID = model.configuration.root.rings[0].id
            guard let folderID = model.addFolder(named: "Design", toRing: ringID, onPage: rootID) else {
                TestRunner.shared.recordFailure("Folder should be created")
                return
            }
            let folderIcon: () -> String? = { FolderNavigator.findPage(id: folderID, in: model.configuration.root)?.customIconFilename }
            let png = try writeSamplePNG(in: store.configDirectory, name: "source.png")

            model.importCustomFolderIcon(pageID: folderID, from: png)
            let first = folderIcon()
            model.importCustomFolderIcon(pageID: folderID, from: png)
            let second = folderIcon()
            assertTrue(first != nil && second != nil && first != second)
            assertTrue(iconExists(store, first), "Replaced icon is kept while Undo could still need it")

            // Undo brings the first icon back, and its file is still there.
            model.undoManager.undo()
            assertEqual(folderIcon(), first)
            assertTrue(iconExists(store, first))
            model.undoManager.redo()
            assertEqual(folderIcon(), second)

            // Deleting the folder keeps its icon until the session ends…
            let folderItemID = model.configuration.root.rings[0].items.first { $0.folderPage?.id == folderID }!.id
            model.deleteItem(itemID: folderItemID)
            assertTrue(iconExists(store, second))

            // …then every unreferenced icon is removed and the undo history is cleared.
            model.finalizeEditingSession()
            assertFalse(iconExists(store, first), "Replaced icon removed at session end")
            assertFalse(iconExists(store, second), "Deleted folder's icon removed at session end")
            assertFalse(model.undoManager.canUndo, "Undo history ends with the session")

            // Icons still referenced are never removed.
            let rootRing = model.configuration.root.rings[0].id
            guard let keptFolder = model.addFolder(named: "Kept", toRing: rootRing, onPage: rootID) else { return }
            model.importCustomFolderIcon(pageID: keptFolder, from: png)
            let kept = FolderNavigator.findPage(id: keptFolder, in: model.configuration.root)?.customIconFilename
            model.finalizeEditingSession()
            assertTrue(iconExists(store, kept), "Referenced icon must survive session end")
        }

        runner.test("export embeds custom icons and import restores them into a fresh configuration folder") {
            let source = ConfigurationStore(configDirectory: makeTempDir("export-icons-src"))
            let png = try writeSamplePNG(in: source.configDirectory, name: "source.png")
            let filename = try source.importCustomIcon(from: png)
            var config = ConfigurationStore.makeStarterConfiguration()
            config.root.rings[0].items.append(.folder(page: OrbitalPage(
                name: "Custom",
                rings: [OrbitalRing(name: "Inner")],
                customIconFilename: filename
            )))
            let backupURL = source.configDirectory.appendingPathComponent("backup.json")
            try source.exportConfiguration(config, to: backupURL)

            let destination = ConfigurationStore(configDirectory: makeTempDir("export-icons-dst"))
            let result = try destination.importConfigurationWithReport(from: backupURL)
            assertEqual(result.configuration, config)
            assertEqual(result.restoredIconFilenames, [filename])
            assertTrue(iconExists(destination, filename), "Embedded icon written into the new icons folder")

            // Older builds decode the same backup strictly, ignoring the extra key.
            let strict = try destination.decodeAndValidate(data: Data(contentsOf: backupURL))
            assertEqual(strict, config)
        }

        runner.test("individually invalid values are repaired in place instead of discarding the configuration") {
            let store = ConfigurationStore(configDirectory: makeTempDir("repair"))
            var damaged = ConfigurationStore.makeStarterConfiguration()
            damaged.hotkey = HotkeyConfiguration(keyCode: UInt32(kVK_ANSI_A), modifiers: [.shift])
            damaged.appearance.hoverScale = 1.25
            damaged.appearance.iconSize = 400
            damaged.root.rings.append(OrbitalRing(
                name: "   ",
                items: [
                    .application(name: "Calculator", bundleIdentifier: "com.apple.calculator", path: "/System/Applications/Calculator.app"),
                    .application(name: "Broken", bundleIdentifier: nil, path: "relative/Broken.app")
                ],
                radiusOverride: 5000
            ))
            let originalData = try JSONEncoder().encode(damaged)
            try store.ensureDirectoriesExist()
            try originalData.write(to: store.configFileURL)

            let report = store.load()
            assertFalse(report.recoveredFromCorruption, "Repairable values must not trigger a full reset")
            assertEqual(report.repairNotes.count, 6, "Notes: \(report.repairNotes)")
            let repaired = report.configuration
            guard repaired.root.rings.count == 2 else {
                TestRunner.shared.recordFailure("Expected both rings to survive repair, got \(repaired.root.rings.count)")
                return
            }
            assertEqual(repaired.hotkey, .defaultHotkey)
            assertEqual(repaired.appearance.hoverScale, 1.2)
            assertEqual(repaired.appearance.iconSize, 96)
            let outer = repaired.root.rings[1]
            assertEqual(outer.name, "Ring 2")
            assertEqual(outer.radiusOverride, ConfigurationValidator.radiusOverrideRange.upperBound)
            assertEqual(outer.items.map(\.displayName), ["Calculator"], "Only the unusable item is dropped")
            assertEqual(repaired.root.rings[0], damaged.root.rings[0], "Untouched rings are preserved exactly")

            if let backup = report.preRepairBackupPath {
                assertEqual(try Data(contentsOf: URL(fileURLWithPath: backup)), originalData, "Original kept byte-for-byte")
            } else {
                TestRunner.shared.recordFailure("Expected a pre-repair backup copy")
            }
            let second = store.load()
            assertTrue(second.repairNotes.isEmpty, "Repaired values were persisted")
            assertEqual(second.configuration, repaired)
        }

        runner.test("a configuration from a newer Orbital version is left untouched and flagged rather than repaired") {
            let store = ConfigurationStore(configDirectory: makeTempDir("newer"))
            var future = ConfigurationStore.makeStarterConfiguration()
            future.schemaVersion = OrbitalConfiguration.currentSchemaVersion + 1
            try store.ensureDirectoriesExist()
            let original = try JSONEncoder().encode(future)
            try original.write(to: store.configFileURL)

            let report = store.load()
            assertTrue(report.recoveredFromCorruption)
            assertTrue(report.savedByNewerVersion)
            assertTrue(report.repairNotes.isEmpty)
            assertEqual(report.corruptedBackupPath, nil, "Nothing is moved aside")
            assertEqual(try Data(contentsOf: store.configFileURL), original, "The newer file stays byte-for-byte")
            assertTrue(store.isProtectingNewerConfiguration)
        }
    }
}
