import AppKit
import Carbon
import Foundation

@MainActor
func runShortcutFeatureTests() async {
    let runner = TestRunner.shared

    let baseTmp = ProcessInfo.processInfo.environment["ORBITAL_TEST_TMPDIR"]
        ?? FileManager.default.temporaryDirectory.path

    func makeTempDir(_ label: String) -> URL {
        let dir = URL(fileURLWithPath: baseTmp, isDirectory: true)
            .appendingPathComponent("shortcut-\(label)-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    func makeModel(_ label: String) -> (model: OrbitalAppModel, store: ConfigurationStore, hotkeys: HotkeyManager) {
        let store = ConfigurationStore(configDirectory: makeTempDir(label))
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
        return (model, store, hotkeys)
    }

    func makeSamplePNGData(dark: Bool = false) -> Data {
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 32, pixelsHigh: 32,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        )!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        if dark {
            NSColor.clear.setFill()
            NSRect(x: 0, y: 0, width: 32, height: 32).fill()
            NSColor.black.setFill()
            NSRect(x: 8, y: 8, width: 16, height: 16).fill()
        } else {
            NSColor.systemBlue.setFill()
            NSRect(x: 0, y: 0, width: 32, height: 32).fill()
        }
        NSGraphicsContext.restoreGraphicsState()
        return rep.representation(using: .png, properties: [:])!
    }

    func iconExists(_ store: ConfigurationStore, _ filename: String?) -> Bool {
        guard let filename, let url = store.customIconURL(for: filename) else { return false }
        return FileManager.default.fileExists(atPath: url.path)
    }

    func key(_ characters: String, _ keyCode: Int) -> NSEvent {
        NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
            context: nil, characters: characters, charactersIgnoringModifiers: characters,
            isARepeat: false, keyCode: UInt16(keyCode)
        )!
    }

    await runner.suiteAsync("Shortcuts: URLs, Files, Icons, Validation & Launcher") {
        runner.test("URL normalization accepts websites, bare domains, local hosts, and app schemes while blocking unsafe schemes") {
            assertEqual(ShortcutService.normalizeURLString("https://facebook.com"), "https://facebook.com")
            assertEqual(ShortcutService.normalizeURLString("facebook.com"), "https://facebook.com")
            assertEqual(ShortcutService.normalizeURLString("www.github.com/apple/swift"), "https://www.github.com/apple/swift")
            assertEqual(ShortcutService.normalizeURLString("localhost:3000"), "http://localhost:3000")
            assertEqual(ShortcutService.normalizeURLString("192.168.1.10:8123/lovelace"), "http://192.168.1.10:8123/lovelace")
            assertEqual(ShortcutService.normalizeURLString("homeassistant.local:8123"), "http://homeassistant.local:8123")
            assertEqual(ShortcutService.normalizeURLString("mailto:team@example.com"), "mailto:team@example.com")
            assertEqual(ShortcutService.normalizeURLString("obsidian://open?vault=Notes"), "obsidian://open?vault=Notes")
            assertEqual(
                ShortcutService.normalizeURLString("shortcuts://run-shortcut?name=Morning Routine"),
                "shortcuts://run-shortcut?name=Morning%20Routine"
            )

            // Blocked / unsafe / malformed URLs
            assertEqual(ShortcutService.normalizeURLString("javascript:alert(1)"), nil)
            assertEqual(ShortcutService.normalizeURLString("JAVASCRIPT:void(0)"), nil)
            assertEqual(ShortcutService.normalizeURLString("data:text/html,<h1>x</h1>"), nil)
            assertEqual(ShortcutService.normalizeURLString("vbscript:msgbox(1)"), nil)
            assertEqual(ShortcutService.normalizeURLString("blob:https://example.com/1"), nil)
            assertEqual(ShortcutService.normalizeURLString("file:///etc/passwd"), nil)
            assertEqual(ShortcutService.normalizeURLString(""), nil)
            assertEqual(ShortcutService.normalizeURLString("   "), nil)
            assertEqual(ShortcutService.normalizeURLString("not a url"), nil)
            assertEqual(ShortcutService.normalizeURLString("https://"), nil)
            assertEqual(ShortcutService.normalizeURLString("mailto:"), nil)
            assertEqual(ShortcutService.normalizeURLString("https://example.com\nnewline"), nil)

            assertTrue(ShortcutService.validationMessage(forTarget: "file:///tmp", kind: .url)?.contains("File or Folder") == true)
            assertTrue(ShortcutService.validationMessage(forTarget: "javascript:alert(1)", kind: .url)?.contains("blocked") == true)
            assertEqual(ShortcutService.validationMessage(forTarget: "facebook.com", kind: .url), nil)
            assertEqual(ShortcutService.validationMessage(forTarget: "/tmp", kind: .filePath), nil)
            assertTrue(ShortcutService.validationMessage(forTarget: "relative/file.txt", kind: .filePath) != nil)
        }

        runner.test("suggested names, display destinations, monograms, and auto symbols derive cleanly") {
            assertEqual(ShortcutService.suggestedName(forTarget: "https://facebook.com", kind: .url), "Facebook")
            assertEqual(ShortcutService.suggestedName(forTarget: "https://www.github.com/apple", kind: .url), "GitHub")
            assertEqual(ShortcutService.suggestedName(forTarget: "https://docs.github.com", kind: .url), "GitHub Docs")
            assertEqual(ShortcutService.suggestedName(forTarget: "mailto:alice@example.com", kind: .url), "alice@example.com")
            assertEqual(ShortcutService.suggestedName(forTarget: "shortcuts://run-shortcut?name=Focus", kind: .url), "Focus")

            let fb = ShortcutReference(name: "Facebook", targetKind: .url, target: "https://www.facebook.com/")
            assertEqual(fb.displayDestination, "facebook.com")
            assertTrue(fb.isWebURL)
            assertEqual(ShortcutService.monogramText(for: fb), "F")
            assertEqual(ShortcutService.automaticSymbolName(for: fb), nil)

            let gh = ShortcutReference(name: "Swift", targetKind: .url, target: "https://github.com/apple/swift/")
            assertEqual(gh.displayDestination, "github.com/apple/swift")

            let mail = ShortcutReference(name: "Email Team", targetKind: .url, target: "mailto:team@example.com")
            assertFalse(mail.isWebURL)
            assertEqual(ShortcutService.automaticSymbolName(for: mail), "envelope.fill")

            let homeDocs = (NSHomeDirectory() as NSString).appendingPathComponent("Documents")
            let fileRef = ShortcutReference(name: "Documents", targetKind: .filePath, target: homeDocs)
            assertEqual(fileRef.displayDestination, "~/Documents")
        }

        runner.test("shortcuts round-trip through JSON persistence with lenient decoding and strict validation") {
            let dir = makeTempDir("persist")
            let store = ConfigurationStore(configDirectory: dir)
            let png = makeSamplePNGData()
            let iconFile = try store.importCustomIconData(png, prefix: "shortcut")
            assertTrue(iconFile.hasPrefix("shortcut-"))

            var config = ConfigurationStore.makeStarterConfiguration()
            config.behavior.showShortcutDestinationsInTooltips = false
            let urlItem = OrbitalItem.shortcut(
                name: "Facebook",
                targetKind: .url,
                target: "https://facebook.com",
                symbolName: nil,
                customIconFilename: iconFile,
                badgeAccent: .blue
            )
            let fileItem = OrbitalItem.shortcut(
                name: "Temp Folder",
                targetKind: .filePath,
                target: dir.path,
                symbolName: "folder.fill",
                customIconFilename: nil,
                badgeAccent: .orange
            )
            config.root.rings[0].items.append(contentsOf: [urlItem, fileItem])

            try store.save(config)
            let reloaded = store.load()
            assertFalse(reloaded.recoveredFromCorruption)
            assertTrue(reloaded.repairNotes.isEmpty)
            assertEqual(reloaded.configuration, config)

            // Lenient decoding: legacy BehaviorConfiguration without new field defaults true; unknown badgeAccent falls back to nil.
            let legacyBehavior = try JSONDecoder().decode(BehaviorConfiguration.self, from: Data(#"{"showTooltips": true}"#.utf8))
            assertTrue(legacyBehavior.showShortcutDestinationsInTooltips)

            let futureShortcutJSON = Data("""
            {
              "id": "\(UUID().uuidString)",
              "type": "shortcut",
              "name": "Future",
              "targetKind": "url",
              "target": "https://example.com",
              "badgeAccent": "ultraviolet"
            }
            """.utf8)
            let decodedFuture = try JSONDecoder().decode(OrbitalItem.self, from: futureShortcutJSON)
            assertEqual(decodedFuture.shortcutReference?.name, "Future")
            assertEqual(decodedFuture.shortcutReference?.badgeAccent, nil)

            // Validator rejects empty name, unsafe URL, relative path, and traversal icon filename.
            var emptyName = config
            emptyName.root.rings[0].items = [.shortcut(name: "  ", targetKind: .url, target: "https://example.com")]
            assertThrows(ConfigurationValidationError.self) { try ConfigurationValidator.validate(emptyName) }

            var badURL = config
            badURL.root.rings[0].items = [.shortcut(name: "XSS", targetKind: .url, target: "javascript:alert(1)")]
            assertThrows(ConfigurationValidationError.self) { try ConfigurationValidator.validate(badURL) }

            var badFile = config
            badFile.root.rings[0].items = [.shortcut(name: "Rel", targetKind: .filePath, target: "relative/doc.pdf")]
            assertThrows(ConfigurationValidationError.self) { try ConfigurationValidator.validate(badFile) }

            var badIcon = config
            badIcon.root.rings[0].items = [.shortcut(name: "EvilIcon", targetKind: .url, target: "https://example.com", customIconFilename: "../secret.png")]
            assertThrows(ConfigurationValidationError.self) { try ConfigurationValidator.validate(badIcon) }
        }

        runner.test("ConfigurationRepair fixes bare shortcut URLs, empty names, and unsafe icon names, and drops unrepairable shortcuts") {
            let store = ConfigurationStore(configDirectory: makeTempDir("repair"))
            var damaged = ConfigurationStore.makeStarterConfiguration()
            damaged.root.rings[0].items = [
                .shortcut(name: "   ", targetKind: .url, target: "facebook.com", customIconFilename: "../bad.png"),
                .shortcut(name: "Blocked", targetKind: .url, target: "javascript:alert(1)"),
                .shortcut(name: "RelFile", targetKind: .filePath, target: "relative/path"),
                .shortcut(name: "Good", targetKind: .url, target: "https://github.com")
            ]

            try store.ensureDirectoriesExist()
            try JSONEncoder().encode(damaged).write(to: store.configFileURL)

            let report = store.load()
            assertFalse(report.recoveredFromCorruption, "Repairable shortcuts must not reset the whole config")
            let items = report.configuration.root.rings[0].items
            assertEqual(items.count, 2, "Only unrepairable shortcuts are dropped: \(items.map(\.displayName))")
            assertEqual(items[0].shortcutReference?.target, "https://facebook.com")
            assertEqual(items[0].shortcutReference?.name, "Facebook")
            assertEqual(items[0].shortcutReference?.customIconFilename, nil)
            assertEqual(items[1].shortcutReference?.name, "Good")
            assertTrue(report.repairNotes.count >= 5)
        }

        runner.test("export/import embeds shortcut custom icons and session-end GC cleans replaced/cancelled icons with Undo safety") {
            let (model, store, hotkeys) = makeModel("icon-gc")
            defer { hotkeys.unregisterAll() }
            let rootID = model.configuration.root.id
            let ringID = model.configuration.root.rings[0].id

            let icon1 = try store.importCustomIconData(makeSamplePNGData(), prefix: "shortcut")
            let icon2 = try store.importCustomIconData(makeSamplePNGData(dark: true), prefix: "shortcut")
            let tempCancelled = try store.importCustomIconData(makeSamplePNGData(), prefix: "shortcut")

            // Add shortcut referencing icon1
            let addedID = model.addShortcut(
                ShortcutReference(name: "Facebook", targetKind: .url, target: "facebook.com", customIconFilename: icon1),
                toRing: ringID,
                onPage: rootID
            )
            assertTrue(addedID != nil)
            assertEqual(
                model.configuration.root.rings[0].items.last?.shortcutReference?.target,
                "https://facebook.com",
                "Model normalizes bare domains on add"
            )
            assertTrue(model.configuration.root.referencedCustomIconFilenames.contains(icon1))

            // Discarding temporary icons deletes uncommitted temp file without touching referenced icon1
            model.discardUnreferencedTemporaryIcons([tempCancelled, icon1])
            assertFalse(iconExists(store, tempCancelled), "Cancelled temporary icon is deleted")
            assertTrue(iconExists(store, icon1), "Referenced icon is never deleted")

            // Backup export + import restores embedded shortcut icons into a fresh directory
            let backupURL = store.configDirectory.appendingPathComponent("shortcut-backup.json")
            try store.exportConfiguration(model.configuration, to: backupURL)
            let freshStore = ConfigurationStore(configDirectory: makeTempDir("fresh-import"))
            let importResult = try freshStore.importConfigurationWithReport(from: backupURL)
            assertEqual(importResult.restoredIconFilenames, [icon1])
            assertTrue(iconExists(freshStore, icon1), "Imported backup restores shortcut icon")

            // Updating shortcut to icon2 keeps icon1 alive until session ends so Undo works
            assertTrue(model.updateShortcut(
                itemID: addedID!,
                with: ShortcutReference(name: "Facebook", targetKind: .url, target: "https://facebook.com", customIconFilename: icon2)
            ))
            assertTrue(iconExists(store, icon1), "Replaced icon survives for Undo")
            model.undoManager.undo()
            assertEqual(model.configuration.root.rings[0].items.first { $0.id == addedID }?.shortcutReference?.customIconFilename, icon1)
            model.undoManager.redo()
            assertEqual(model.configuration.root.rings[0].items.first { $0.id == addedID }?.shortcutReference?.customIconFilename, icon2)

            // Finalizing session removes replaced icon1 while keeping active icon2
            model.finalizeEditingSession()
            assertFalse(iconExists(store, icon1), "Unreferenced icon removed at session end")
            assertTrue(iconExists(store, icon2), "Active icon survives session end")
        }

        await runner.testAsync("FaviconFetcher parses HTML link tags by quality, skips SVG, and rejects non-HTTP URLs") {
            let html = """
            <html><head>
              <link rel="icon" type="image/svg+xml" href="/logo.svg">
              <link rel="shortcut icon" href="/favicon.ico">
              <link rel="icon" type="image/png" sizes="32x32" href="assets/icon-32.png">
              <link rel="apple-touch-icon" sizes="180x180" href="/apple-touch-icon.png">
              <link rel="icon" type="image/png" sizes="96x96" href="https://cdn.example.com/icon-96.png">
            </head><body></body></html>
            """
            let base = URL(string: "https://example.com/app/home")!
            let urls = FaviconFetcher.extractIconCandidateURLs(fromHTML: html, baseURL: base)
            assertEqual(urls.map(\.absoluteString), [
                "https://example.com/apple-touch-icon.png",
                "https://cdn.example.com/icon-96.png",
                "https://example.com/app/assets/icon-32.png",
                "https://example.com/favicon.ico"
            ], "Apple touch icon ranks first, then largest PNG, then ICO; SVG skipped")

            let fallbacks = FaviconFetcher.fallbackOriginIconURLs(for: URL(string: "https://example.com/some/path?x=1")!)
            assertEqual(fallbacks.map(\.absoluteString), [
                "https://example.com/apple-touch-icon.png",
                "https://example.com/apple-touch-icon-precomposed.png",
                "https://example.com/favicon.ico"
            ])

            do {
                _ = try await FaviconFetcher.fetchBestIconData(for: URL(string: "mailto:test@example.com")!)
                TestRunner.shared.recordFailure("Non-HTTP URL must throw FaviconFetchError.unsupportedURL")
            } catch let error as FaviconFetchError {
                assertEqual(error, .unsupportedURL)
            }
        }

        runner.test("Shortcut icons render crisply across all modes and IconCache caches them") {
            let dir = makeTempDir("icons-render")
            let store = ConfigurationStore(configDirectory: dir)
            let appService = ApplicationService()
            let shortcutService = ShortcutService()
            let cache = IconCache(applicationService: appService, configStore: store, shortcutService: shortcutService)

            let darkIcon = try store.importCustomIconData(makeSamplePNGData(dark: true), prefix: "shortcut")
            let existingFile = dir.appendingPathComponent("notes.txt")
            try "hello".write(to: existingFile, atomically: true, encoding: .utf8)

            let webMonogram = ShortcutReference(name: "Facebook", targetKind: .url, target: "https://facebook.com")
            let webSymbol = ShortcutReference(name: "Mail", targetKind: .url, target: "https://mail.example.com", symbolName: "envelope.fill", badgeAccent: .green)
            let webCustomDark = ShortcutReference(name: "GitHub", targetKind: .url, target: "https://github.com", customIconFilename: darkIcon)
            let fileReal = ShortcutReference(name: "Notes", targetKind: .filePath, target: existingFile.path)
            let fileMissing = ShortcutReference(name: "Gone", targetKind: .filePath, target: "/tmp/orbital-does-not-exist-\(UUID().uuidString)")

            for ref in [webMonogram, webSymbol, webCustomDark, fileReal, fileMissing] {
                let img = cache.shortcutIcon(for: ref)
                assertTrue(img.isValid && img.size.width > 0 && img.size.height > 0, "Expected valid icon for \(ref.name)")
            }

            // Cached lookup returns identical object instance for unchanged shortcut
            let first = cache.shortcutIcon(for: webMonogram)
            let second = cache.shortcutIcon(for: webMonogram)
            assertTrue(first === second, "IconCache should return cached shortcut icon instance")

            // File resolution distinguishes existing vs missing
            if case .availableFile(let url, let isDir) = shortcutService.resolve(fileReal) {
                assertEqual(url.path, existingFile.standardizedFileURL.path)
                assertFalse(isDir)
            } else {
                TestRunner.shared.recordFailure("Existing file shortcut should resolve as .availableFile")
            }
            assertFalse(shortcutService.resolve(fileMissing).isAvailable)
        }

        runner.test("Launcher search, tooltips, context menus, and NSControl-free hierarchy support shortcuts") {
            let dir = makeTempDir("launcher")
            let store = ConfigurationStore(configDirectory: dir)
            let existingDir = dir.appendingPathComponent("Projects", isDirectory: true)
            try FileManager.default.createDirectory(at: existingDir, withIntermediateDirectories: true)

            let appService = ApplicationService()
            let shortcutService = ShortcutService()
            let cache = IconCache(applicationService: appService, configStore: store, shortcutService: shortcutService)

            let social = OrbitalItem.shortcut(name: "Social", targetKind: .url, target: "https://facebook.com")
            let projects = OrbitalItem.shortcut(name: "Projects", targetKind: .filePath, target: existingDir.path)
            let ghost = OrbitalItem.shortcut(name: "Ghost File", targetKind: .filePath, target: "/tmp/orbital-missing-\(UUID().uuidString)")
            let safari = OrbitalItem.application(name: "Safari", bundleIdentifier: nil, path: "/Applications/OrbitalTest-Safari.app")

            let page = OrbitalPage(name: "Root", rings: [OrbitalRing(name: "Inner", items: [safari, social, projects, ghost])])
            let layout = RingLayoutEngine().layout(page: page, appearance: .default, availableBounds: CGRect(x: 0, y: 0, width: 1728, height: 1080))
            assertTrue(RingLayoutEngine.verifyNoOverlaps(layout).isEmpty)

            // Search matches shortcut domain even when display name is an alias ("Social" -> facebook.com)
            assertEqual(LauncherSearch.bestMatchIndex(query: "face", items: page.rings[0].items), 1)
            assertEqual(LauncherSearch.bestMatchIndex(query: "soc", items: page.rings[0].items), 1)
            // Direct displayName match outranks domain match
            let nameVsDomain = [
                OrbitalItem.shortcut(name: "News", targetKind: .url, target: "https://safari.example.com"),
                safari
            ]
            assertEqual(LauncherSearch.bestMatchIndex(query: "saf", items: nameVsDomain), 1)

            // Render in LauncherRadialView and verify tooltips + domain search + zero NSControl subviews
            let wc = LauncherWindowController()
            defer { wc.teardown() }
            let rv = wc.radialView
            rv.frame = CGRect(origin: .zero, size: layout.panelSize)
            rv.render(
                layout: layout,
                page: page,
                appearance: .default,
                showTooltips: true,
                isAtRoot: true,
                iconCache: cache,
                applicationService: appService,
                shortcutService: shortcutService,
                showShortcutDestinationsInTooltips: true
            )

            // Zero NSControl subviews inside page container (memory hygiene invariant)
            let hasControls = rv.activePageContainerForTesting.subviews.contains { $0 is NSControl }
            assertFalse(hasControls, "Shortcut items must not insert NSControl subviews")

            // Tooltip with destinations ON
            let socialLayout = layout.rings[0].items[1]
            rv.updateHover(atPagePoint: socialLayout.center)
            assertEqual(rv.tooltipTextForTesting, "Social · facebook.com")

            // Tooltip for missing file shortcut
            let ghostLayout = layout.rings[0].items[3]
            rv.updateHover(atPagePoint: ghostLayout.center)
            assertEqual(rv.tooltipTextForTesting, "Ghost File (Missing)")

            // Type-to-search by domain ("face") selects Social
            for ch in "face" {
                _ = rv.handleKeyDown(key(String(ch), 0))
            }
            assertEqual(rv.hoveredItemIDForTesting, social.id, "Typing domain selects aliased shortcut")

            // Tooltip with destinations OFF
            rv.render(
                layout: layout,
                page: page,
                appearance: .default,
                showTooltips: true,
                isAtRoot: true,
                iconCache: cache,
                applicationService: appService,
                shortcutService: shortcutService,
                showShortcutDestinationsInTooltips: false
            )
            rv.updateHover(atPagePoint: socialLayout.center)
            assertEqual(rv.tooltipTextForTesting, "Social")

            // Context menus for URL, existing file, and missing file shortcuts
            let controller = LauncherController(
                configuration: OrbitalConfiguration(root: page),
                layoutEngine: RingLayoutEngine(),
                iconCache: cache,
                applicationService: appService,
                shortcutService: shortcutService
            )
            defer { controller.teardown() }
            let titles: (OrbitalItem) -> [String] = { item in
                (controller.makeContextMenu(for: item)?.items ?? []).filter { !$0.isSeparatorItem }.map(\.title)
            }
            assertEqual(titles(social), ["Open Link", "Copy URL", "Edit in Settings…"])
            assertEqual(titles(projects), ["Open", "Show in Finder", "Copy Path", "Edit in Settings…"])
            assertEqual(titles(ghost), ["Repair “Ghost File” in Settings…"])
        }
    }
}
