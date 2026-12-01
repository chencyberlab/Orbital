import AppKit
import Darwin
import Foundation

/// Regression tests for shortcut hardening: URL edge cases, honest save results, `~` repair, orphaned-icon
/// cleanup, decompression-bomb guards, favicon fetch cancellation/time budget, bounded icon cache entries,
/// compact tooltips, and fast failure for missing targets.
@MainActor
func runShortcutHardeningTests() async {
    let runner = TestRunner.shared

    let baseTmp = ProcessInfo.processInfo.environment["ORBITAL_TEST_TMPDIR"]
        ?? FileManager.default.temporaryDirectory.path

    func makeTempDir(_ label: String) -> URL {
        let dir = URL(fileURLWithPath: baseTmp, isDirectory: true)
            .appendingPathComponent("shortcut-hardening-\(label)-\(UUID().uuidString.prefix(8))", isDirectory: true)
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

    func makePNG(side: Int) -> Data {
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        )!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSColor.systemTeal.setFill()
        NSRect(x: 0, y: 0, width: side, height: side).fill()
        NSGraphicsContext.restoreGraphicsState()
        return rep.representation(using: .png, properties: [:])!
    }

    /// A real, valid 1-bit PNG that is tiny on disk (~45 KB at 9000×9000) but decodes to tens of megabytes:
    /// the "decompression bomb" shape a hostile site could serve as its icon.
    func makeSparsePNG(side: Int) -> Data {
        let bytesPerRow = (side + 7) / 8
        let provider = CGDataProvider(data: Data(count: bytesPerRow * side) as CFData)!
        let image = CGImage(
            width: side, height: side, bitsPerComponent: 1, bitsPerPixel: 1, bytesPerRow: bytesPerRow,
            space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent
        )!
        let out = NSMutableData()
        let destination = CGImageDestinationCreateWithData(out, "public.png" as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, image, nil)
        CGImageDestinationFinalize(destination)
        return out as Data
    }

    func iconExists(_ store: ConfigurationStore, _ filename: String) -> Bool {
        guard let url = store.customIconURL(for: filename) else { return false }
        return FileManager.default.fileExists(atPath: url.path)
    }

    func setModificationDate(_ date: Date, of url: URL) {
        try? FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
    }

    /// A local TCP listener that accepts connections (via the kernel backlog) but never answers.
    final class SilentServer {
        let port: UInt16
        private let fd: Int32

        init?() {
            let socketFD = socket(AF_INET, SOCK_STREAM, 0)
            guard socketFD >= 0 else { return nil }
            var addr = sockaddr_in()
            addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            addr.sin_family = sa_family_t(AF_INET)
            addr.sin_port = 0
            addr.sin_addr.s_addr = inet_addr("127.0.0.1")
            let bound = withUnsafePointer(to: &addr) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(socketFD, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
            }
            guard bound == 0, listen(socketFD, 16) == 0 else { close(socketFD); return nil }
            var actual = sockaddr_in()
            var length = socklen_t(MemoryLayout<sockaddr_in>.size)
            _ = withUnsafeMutablePointer(to: &actual) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(socketFD, $0, &length) }
            }
            fd = socketFD
            port = UInt16(bigEndian: actual.sin_port)
        }

        deinit { close(fd) }
    }

    /// Runs `operation` and reports how it ended, or "timeout" if it is still running after `seconds`.
    func outcome(within seconds: Double, of task: Task<Data, Error>) async -> String {
        await withTaskGroup(of: String.self) { group in
            group.addTask {
                do {
                    _ = try await task.value
                    return "returned"
                } catch is CancellationError {
                    return "cancelled"
                } catch let error as FaviconFetchError {
                    return "fetchError: \(error)"
                } catch {
                    return "other: \(error)"
                }
            }
            group.addTask {
                try? await Task.sleep(for: .seconds(seconds))
                return "timeout"
            }
            let first = await group.next() ?? "timeout"
            group.cancelAll()
            if first == "timeout" { task.cancel() }
            return first
        }
    }

    await runner.suiteAsync("Shortcuts: Hardening, Resource Hygiene & Edge Cases") {
        runner.test("bare-domain URLs keep colons in their path, query, and fragment") {
            assertEqual(
                ShortcutService.normalizeURLString("en.wikipedia.org/wiki/Help:Contents"),
                "https://en.wikipedia.org/wiki/Help:Contents"
            )
            assertEqual(ShortcutService.normalizeURLString("google.com/search?q=time:now"), "https://google.com/search?q=time:now")
            assertEqual(ShortcutService.normalizeURLString("example.com#section"), "https://example.com#section")
            assertEqual(ShortcutService.normalizeURLString("example.com:8443/a?b=c:d"), "https://example.com:8443/a?b=c:d")
            assertEqual(ShortcutService.validationMessage(forTarget: "en.wikipedia.org/wiki/Help:Contents", kind: .url), nil)

            // Unsafe or meaningless inputs are still rejected.
            assertEqual(ShortcutService.normalizeURLString("javascript:alert('a/b')"), nil)
            assertEqual(ShortcutService.normalizeURLString("/javascript:alert(1)"), nil)
            assertEqual(ShortcutService.normalizeURLString("notahost/path:thing"), nil)
        }

        runner.test("adding or editing a shortcut reports failure instead of a silent no-op") {
            let (model, _, hotkeys) = makeModel("honest-save")
            defer { hotkeys.unregisterAll() }
            let rootID = model.configuration.root.id
            let before = model.configuration

            let missingRing = model.addShortcut(
                ShortcutReference(name: "Docs", targetKind: .url, target: "https://example.com"),
                toRing: UUID(),
                onPage: rootID
            )
            assertEqual(missingRing, nil, "A ring that no longer exists must not report success")
            assertTrue(model.lastErrorMessage?.contains("ring") == true, "Got: \(model.lastErrorMessage ?? "nil")")
            assertEqual(model.configuration, before)
            assertFalse(model.undoManager.canUndo, "A rejected add must not register an undo step")

            assertFalse(model.updateShortcut(
                itemID: UUID(),
                with: ShortcutReference(name: "Ghost", targetKind: .url, target: "https://example.com")
            ))
            assertTrue(model.lastErrorMessage?.contains("no longer exists") == true)

            assertEqual(model.addShortcut(
                ShortcutReference(name: "XSS", targetKind: .url, target: "javascript:alert(1)"),
                toRing: model.configuration.root.rings[0].id,
                onPage: rootID
            ), nil)
            assertTrue(model.lastErrorMessage?.contains("blocked") == true)

            // Shortcuts nested inside folders are found and edited.
            guard let folder = model.configuration.root.rings[0].items.compactMap(\.folderPage).first else {
                TestRunner.shared.recordFailure("Starter configuration should contain a folder")
                return
            }
            let nestedID = model.addShortcut(
                ShortcutReference(name: "Nested", targetKind: .url, target: "nested.example.com"),
                toRing: folder.rings[0].id,
                onPage: folder.id
            )
            assertTrue(nestedID != nil)
            assertTrue(model.updateShortcut(
                itemID: nestedID!,
                with: ShortcutReference(name: "Renamed", targetKind: .url, target: "https://nested.example.com")
            ))
            let renamed = FolderNavigator.findPage(id: folder.id, in: model.configuration.root)?
                .rings[0].items.first { $0.id == nestedID }?.shortcutReference?.name
            assertEqual(renamed, "Renamed")
        }

        runner.test("ConfigurationRepair expands ~ in file shortcut paths instead of dropping them") {
            let store = ConfigurationStore(configDirectory: makeTempDir("tilde"))
            var config = ConfigurationStore.makeStarterConfiguration()
            config.root.rings[0].items = [.shortcut(name: "Docs", targetKind: .filePath, target: "~/Documents")]
            try store.ensureDirectoriesExist()
            try JSONEncoder().encode(config).write(to: store.configFileURL)

            let report = store.load()
            assertFalse(report.recoveredFromCorruption)
            let target = report.configuration.root.rings[0].items.first?.shortcutReference?.target
            assertEqual(target, (NSHomeDirectory() as NSString).appendingPathComponent("Documents"))
            assertTrue(report.repairNotes.contains { $0.contains("expanded") }, "Notes: \(report.repairNotes)")
        }

        runner.test("orphaned icon sweep removes only old, unreferenced, Orbital-generated files") {
            let store = ConfigurationStore(configDirectory: makeTempDir("orphans"))
            let png = makePNG(side: 32)
            let referenced = try store.importCustomIconData(png, prefix: "shortcut")
            let orphan = try store.importCustomIconData(png, prefix: "shortcut")
            let folderOrphan = try store.importCustomIconData(png, prefix: "folder")
            let mentionedByBackup = try store.importCustomIconData(png, prefix: "shortcut")
            let recentOrphan = try store.importCustomIconData(png, prefix: "shortcut")
            let userFile = "my-logo.png"
            let tempFile = ".shortcut-\(UUID().uuidString.lowercased()).png.tmp-\(UUID().uuidString)"
            try png.write(to: store.iconsDirectoryURL.appendingPathComponent(userFile))
            try png.write(to: store.iconsDirectoryURL.appendingPathComponent(tempFile))

            let anHourAgo = Date().addingTimeInterval(-3_600)
            for name in [referenced, orphan, folderOrphan, mentionedByBackup, userFile, tempFile] {
                setModificationDate(anHourAgo, of: store.iconsDirectoryURL.appendingPathComponent(name))
            }

            var config = ConfigurationStore.makeStarterConfiguration()
            config.root.rings[0].items.append(
                .shortcut(name: "Kept", targetKind: .url, target: "https://example.com", customIconFilename: referenced)
            )
            try store.save(config)
            let backupURL = store.configDirectory.appendingPathComponent("config.before-repair-2026-12-01T000000-abc123.json")
            try Data(#"{"customIconFilename": "\#(mentionedByBackup)"}"#.utf8).write(to: backupURL)

            assertTrue(ConfigurationStore.isGeneratedIconFilename(orphan))
            assertTrue(ConfigurationStore.isGeneratedIconFilename(folderOrphan))
            assertFalse(ConfigurationStore.isGeneratedIconFilename(userFile))
            assertFalse(ConfigurationStore.isGeneratedIconFilename("shortcut-\(UUID().uuidString).png"), "Upper-case UUIDs are not ours")
            assertFalse(ConfigurationStore.isGeneratedIconFilename("../shortcut-\(UUID().uuidString.lowercased()).png"))

            let removed = store.removeOrphanedCustomIcons(referencedBy: config, minimumAge: 300)
            assertEqual(Set(removed), [orphan, folderOrphan, tempFile])
            assertTrue(iconExists(store, referenced), "Referenced icon kept")
            assertTrue(iconExists(store, mentionedByBackup), "Icon named by a recovery backup kept")
            assertTrue(iconExists(store, recentOrphan), "Recently written icon kept (could be an in-progress import)")
            assertTrue(FileManager.default.fileExists(atPath: store.iconsDirectoryURL.appendingPathComponent(userFile).path))
            assertFalse(iconExists(store, orphan))

            // An unreadable backup means we cannot prove an icon is unused: delete nothing.
            setModificationDate(anHourAgo, of: store.iconsDirectoryURL.appendingPathComponent(recentOrphan))
            try FileManager.default.createDirectory(
                at: store.configDirectory.appendingPathComponent("config.corrupted-unreadable.json", isDirectory: true),
                withIntermediateDirectories: true
            )
            assertEqual(store.removeOrphanedCustomIcons(referencedBy: config, minimumAge: 300), [])
            assertTrue(iconExists(store, recentOrphan))
        }

        runner.test("images declaring huge pixel sizes are rejected before they are decoded") {
            let store = ConfigurationStore(configDirectory: makeTempDir("bomb"))
            let bomb = makeSparsePNG(side: 9_000)
            assertTrue(bomb.count < ConfigurationStore.maxCustomIconBytes / 10, "The bomb is tiny on disk (\(bomb.count) bytes)")
            let sizes = ConfigurationStore.headerPixelSizes(of: bomb)
            assertTrue(sizes.contains { $0.width == 9_000 && $0.height == 9_000 }, "Header parsed without decoding: \(sizes)")
            do {
                _ = try store.importCustomIconData(bomb, prefix: "shortcut")
                TestRunner.shared.recordFailure("A 9000×9000 image must be rejected")
            } catch {
                assertTrue(error.localizedDescription.contains("too large"), "Got: \(error.localizedDescription)")
            }

            // The limits are enforced on both dimension and area, and ordinary icons still import.
            assertThrows(ConfigurationStoreError.self) {
                _ = try ConfigurationStore.normalizedIconPNGData(from: makePNG(side: 64), maxPixelDimension: 32)
            }
            assertThrows(ConfigurationStoreError.self) {
                _ = try ConfigurationStore.normalizedIconPNGData(from: makePNG(side: 64), maxPixelCount: 1_000)
            }
            let normal = try store.importCustomIconData(makePNG(side: 180), prefix: "shortcut")
            assertTrue(iconExists(store, normal))
            let iconsOnDisk = (try? FileManager.default.contentsOfDirectory(atPath: store.iconsDirectoryURL.path)) ?? []
            assertEqual(iconsOnDisk.filter { !$0.hasPrefix(".") }, [normal], "A rejected image leaves no file behind")
        }

        await runner.testAsync("cancelling a site-icon fetch ends promptly with CancellationError, even mid-request") {
            // Cancelled before it starts.
            let early = Task { @MainActor in
                try await FaviconFetcher.fetchBestIconData(for: URL(string: "https://example.com")!)
            }
            early.cancel()
            assertEqual(await outcome(within: 5, of: early), "cancelled")

            // Cancelled while a request is waiting on a server that never answers.
            guard let server = SilentServer() else {
                TestRunner.shared.recordFailure("Could not start the local test listener")
                return
            }
            let url = URL(string: "http://127.0.0.1:\(server.port)/")!
            let started = Date()
            let inFlight = Task.detached {
                try await FaviconFetcher.fetchBestIconData(for: url)
            }
            try? await Task.sleep(for: .milliseconds(300))
            inFlight.cancel()
            assertEqual(await outcome(within: 5, of: inFlight), "cancelled")
            assertTrue(Date().timeIntervalSince(started) < 3, "Cancellation must not wait for network timeouts")
            withExtendedLifetime(server) {}
        }

        await runner.testAsync("a site-icon fetch never runs past its time budget") {
            guard let server = SilentServer() else {
                TestRunner.shared.recordFailure("Could not start the local test listener")
                return
            }
            let url = URL(string: "http://127.0.0.1:\(server.port)/")!
            let started = Date()
            let fetch = Task.detached {
                try await FaviconFetcher.fetchBestIconData(for: url, timeBudget: 1.0)
            }
            let result = await outcome(within: 6, of: fetch)
            let elapsed = Date().timeIntervalSince(started)
            assertTrue(result.hasPrefix("fetchError"), "A slow site ends with a fetch error, got \(result)")
            assertTrue(elapsed < 3, "Budget of 1 s must bound the whole fetch (took \(elapsed) s)")
            withExtendedLifetime(server) {}
        }

        runner.test("cached shortcut icons are flat bitmaps whose cache cost matches their real size") {
            let dir = makeTempDir("flat-icons")
            let store = ConfigurationStore(configDirectory: dir)
            let shortcutService = ShortcutService()
            let cache = IconCache(applicationService: ApplicationService(), configStore: store, shortcutService: shortcutService)
            let custom = try store.importCustomIconData(makePNG(side: 128), prefix: "shortcut")

            let refs = [
                ShortcutReference(name: "Custom", targetKind: .url, target: "https://example.com", customIconFilename: custom),
                ShortcutReference(name: "Monogram", targetKind: .url, target: "https://monogram.example.com"),
                ShortcutReference(name: "Symbol", targetKind: .filePath, target: dir.path, symbolName: "folder.fill")
            ]
            let expectedPixels = Int(IconCache.defaultRenderPointSize * 2)
            for ref in refs {
                let image = cache.shortcutIcon(for: ref)
                assertEqual(image.representations.count, 1, "\(ref.name) should have exactly one representation")
                guard let bitmap = image.representations.first as? NSBitmapImageRep else {
                    TestRunner.shared.recordFailure("\(ref.name) should be a bitmap, not a live drawing closure")
                    continue
                }
                assertEqual(bitmap.pixelsWide, expectedPixels)
                assertEqual(bitmap.pixelsHigh, expectedPixels)
                assertEqual(image.size, NSSize(width: IconCache.defaultRenderPointSize, height: IconCache.defaultRenderPointSize))
            }
        }

        runner.test("tooltips and VoiceOver use a compact destination for long URLs") {
            let longURL = "https://docs.example.com/document/d/1AbCdEfGhIjKlMnOpQrStUvWxYz0123456789/edit?usp=sharing"
            let docs = ShortcutReference(name: "Plan", targetKind: .url, target: longURL)
            let compact = docs.compactDestination()
            assertTrue(compact.count <= 44, "Compact destination too long: \(compact.count)")
            assertTrue(compact.hasPrefix("docs.example.com/"), "Keeps the site: \(compact)")
            assertTrue(compact.contains("…"))
            assertTrue(compact.hasSuffix("/edit"), "Keeps the end of the path: \(compact)")
            let short = ShortcutReference(name: "FB", targetKind: .url, target: "https://facebook.com")
            assertEqual(short.compactDestination(), "facebook.com")

            let item = OrbitalItem.shortcut(docs)
            let page = OrbitalPage(name: "Root", rings: [OrbitalRing(name: "Inner", items: [item])])
            let layout = RingLayoutEngine().layout(page: page, appearance: .default, availableBounds: CGRect(x: 0, y: 0, width: 1728, height: 1080))
            let appService = ApplicationService()
            let shortcutService = ShortcutService()
            let store = ConfigurationStore(configDirectory: makeTempDir("tooltip"))
            let cache = IconCache(applicationService: appService, configStore: store, shortcutService: shortcutService)
            let wc = LauncherWindowController()
            defer { wc.teardown() }
            let rv = wc.radialView
            rv.frame = CGRect(origin: .zero, size: layout.panelSize)
            rv.render(
                layout: layout, page: page, appearance: .default, showTooltips: true, isAtRoot: true,
                iconCache: cache, applicationService: appService, shortcutService: shortcutService,
                showShortcutDestinationsInTooltips: true
            )
            rv.updateHover(atPagePoint: layout.rings[0].items[0].center)
            assertEqual(rv.tooltipTextForTesting, "Plan · \(compact)")
        }

        await runner.testAsync("launching a missing file shortcut fails immediately without opening anything") {
            let service = ShortcutService()
            let missing = ShortcutReference(
                name: "Gone",
                targetKind: .filePath,
                target: "/tmp/orbital-missing-\(UUID().uuidString)"
            )
            var received: Result<URL, ShortcutLaunchError>?
            service.launch(missing) { received = $0 }
            guard case .failure(.targetMissing(let name, _))? = received else {
                TestRunner.shared.recordFailure("Expected synchronous .targetMissing, got \(String(describing: received))")
                return
            }
            assertEqual(name, "Gone")
        }
    }
}
