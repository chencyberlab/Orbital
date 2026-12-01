import AppKit
import Carbon
import Foundation

@MainActor
func runServicesIntegrationTests() async {
    let runner = TestRunner.shared

    let baseTmp = ProcessInfo.processInfo.environment["ORBITAL_TEST_TMPDIR"]
        ?? FileManager.default.temporaryDirectory.path

    await runner.suiteAsync("Services, Hotkey, IconCache & Launcher View Integration") {
        runner.test("HotkeyConfiguration formatting, normalization, and validation") {
            let def = HotkeyConfiguration.defaultHotkey
            assertEqual(def.displayString, "⌃⌥Space")
            assertTrue(def.isValid)

            let unsorted = HotkeyConfiguration(keyCode: UInt32(kVK_ANSI_O), modifiers: [.command, .control, .command])
            assertEqual(unsorted.modifiers, [.control, .command])
            assertEqual(unsorted.displayString, "⌃⌘O")

            let modOnly = HotkeyConfiguration(keyCode: UInt32(kVK_Command), modifiers: [.option])
            assertFalse(modOnly.isValid)
        }

        runner.test("HotkeyManager registers, switches, suspends for recording, and unregisters cleanly on macOS 27") {
            let mgr = HotkeyManager()
            let first = HotkeyConfiguration(keyCode: UInt32(kVK_F12), modifiers: [.control, .option, .shift])
            let r1 = mgr.register(first)
            if case .failure(let err) = r1 {
                TestRunner.shared.recordFailure("Expected F12+Ctrl+Opt+Shift registration to succeed: \(err)")
            }
            assertEqual(mgr.status, .registered(first))

            // Invalid hotkey does NOT clobber current working registration
            let invalid = HotkeyConfiguration(keyCode: UInt32(kVK_Space), modifiers: [])
            let rInvalid = mgr.register(invalid)
            if case .success = rInvalid {
                TestRunner.shared.recordFailure("Expected invalid hotkey to fail")
            }
            assertEqual(mgr.currentHotkey, first)
            assertEqual(mgr.status, .registered(first))

            // Suspend & resume during shortcut recording
            mgr.suspendForRecording()
            assertEqual(mgr.status, .suspendedForRecording)
            mgr.resumeAfterRecording()
            assertEqual(mgr.status, .registered(first))

            mgr.unregisterAll()
            assertEqual(mgr.status, .unregistered)
            assertEqual(mgr.currentHotkey, nil)
        }

        await runner.testAsync("ApplicationService discovers system apps cleanly without traversing inside .app bundles") {
            let appService = ApplicationService()
            let apps = await appService.discoverApplications()
            assertTrue(!apps.isEmpty, "Should discover installed macOS applications")

            // Verify Terminal in /System/Applications/Utilities is discovered
            let hasSystemUtility = apps.contains { $0.path.contains("/System/Applications/Utilities/") }
            assertTrue(hasSystemUtility, "Should discover utilities in /System/Applications/Utilities")

            // Verify zero nested .app inside .app paths were returned
            for app in apps {
                let components = app.path.split(separator: "/")
                let appSegments = components.filter { $0.lowercased().hasSuffix(".app") }
                assertEqual(appSegments.count, 1, "Must not descend inside app bundle: \(app.path)")
            }

            // Verify bundle ID deduplication
            let bundleIDs = apps.compactMap(\.bundleIdentifier)
            assertEqual(Set(bundleIDs).count, bundleIDs.count, "Discovered apps should be deduplicated by bundle ID")
        }

        runner.test("ApplicationService resolution handles available, moved, mismatched, and missing apps safely") {
            let appService = ApplicationService()
            let calcPath = "/System/Applications/Calculator.app"
            if FileManager.default.fileExists(atPath: calcPath) {
                let validRef = ApplicationReference(name: "Calculator", bundleIdentifier: "com.apple.calculator", path: calcPath)
                let res = appService.resolve(validRef)
                assertEqual(res, .available(url: URL(fileURLWithPath: calcPath)))

                // Moved path resolves by bundle ID
                let movedRef = ApplicationReference(name: "Calculator", bundleIdentifier: "com.apple.calculator", path: "/Applications/MovedAway/Calculator.app")
                let movedRes = appService.resolve(movedRef)
                if case .moved(let url, _) = movedRes {
                    assertEqual(url.path, calcPath)
                } else {
                    TestRunner.shared.recordFailure("Expected .moved resolution via bundle ID, got \(movedRes)")
                }

                // Mismatched bundle ID at existing path MUST NOT launch the wrong app!
                let mismatchedRef = ApplicationReference(name: "FakeApp", bundleIdentifier: "local.nonexistent.mismatch.bundle", path: calcPath)
                let mismatchRes = appService.resolve(mismatchedRef)
                if case .missing = mismatchRes {
                    // Good! Refused to silently resolve to Calculator.app
                } else {
                    TestRunner.shared.recordFailure("Expected .missing for mismatched bundle ID at existing path, got \(mismatchRes)")
                }
            }

            let missingRef = ApplicationReference(name: "GhostApp", bundleIdentifier: "local.nonexistent.ghost", path: "/Applications/DoesNotExist999.app")
            let missingRes = appService.resolve(missingRef)
            assertFalse(missingRes.isAvailable)
        }

        runner.test("RunningApplicationsSnapshot accurately matches running apps by bundle ID or path") {
            let synthetic = RunningApplicationsSnapshot(
                bundleIdentifiers: ["com.apple.Safari"],
                bundlePaths: ["/Applications/CustomTool.app"]
            )
            let byID = ApplicationReference(name: "Safari", bundleIdentifier: "com.apple.Safari", path: "/Moved/Safari.app")
            let byPath = ApplicationReference(name: "CustomTool", bundleIdentifier: nil, path: "/Applications/CustomTool.app")
            let notRunning = ApplicationReference(name: "IdleApp", bundleIdentifier: "local.not.running", path: "/Applications/IdleApp.app")

            assertTrue(synthetic.isRunning(byID))
            assertTrue(synthetic.isRunning(byPath))
            assertFalse(synthetic.isRunning(notRunning))

            // Verify live NSWorkspace snapshot executes cleanly without error
            let appService = ApplicationService()
            let liveSnapshot = appService.runningApplicationsSnapshot()
            assertFalse(liveSnapshot.isRunning(notRunning))
        }

        runner.test("IconCache respects bounds, normalizes icons, and prewarms cleanly") {
            let dir = URL(fileURLWithPath: baseTmp, isDirectory: true).appendingPathComponent("icon-cache-\(UUID().uuidString.prefix(6))", isDirectory: true)
            let store = ConfigurationStore(configDirectory: dir)
            let appService = ApplicationService()
            let cache = IconCache(applicationService: appService, configStore: store, maxItemCount: 32, maxCostBytes: 4 * 1024 * 1024)

            assertEqual(cache.countLimit, 32)
            assertEqual(cache.totalCostLimit, 4 * 1024 * 1024)

            let starter = ConfigurationStore.makeStarterConfiguration()
            cache.prewarm(page: starter.root)

            let missingItem = OrbitalItem.application(name: "Missing", bundleIdentifier: "local.missing", path: "/Applications/Missing999.app")
            let missingIcon = cache.icon(for: missingItem)
            assertTrue(missingIcon.size.width > 0 && missingIcon.size.height > 0)

            let folderItem = OrbitalItem.folder(page: OrbitalPage(name: "Dev", rings: [OrbitalRing(name: "Inner")]))
            let folderIcon = cache.icon(for: folderItem)
            assertEqual(folderIcon.size, NSSize(width: IconCache.defaultRenderPointSize, height: IconCache.defaultRenderPointSize))
        }

        runner.test("all built-in categorized folder icon SF Symbols resolve cleanly on macOS 27") {
            let presets = OrbitalSymbols.allFolderIconPresets
            assertTrue(presets.count >= 45, "Expected rich categorized preset library")
            for preset in presets {
                let sym = NSImage(systemSymbolName: preset.symbolName, accessibilityDescription: preset.label)
                assertTrue(sym != nil, "SF Symbol '\(preset.symbolName)' (\(preset.label)) failed to resolve")
                let rendered = OrbitalSymbols.makeFolderIcon(
                    page: OrbitalPage(name: preset.label, rings: [], symbolName: preset.symbolName),
                    customImage: nil,
                    targetSize: 64
                )
                assertEqual(rendered.size, NSSize(width: 64, height: 64))
            }
        }

        runner.test("Finance & Markets icons exist, are searchable, and every symbol appears in exactly one category") {
            let finance = OrbitalSymbols.folderIconCategories.first { $0.title == "Finance & Markets" }
            let financeSymbols = Set(finance?.presets.map(\.symbolName) ?? [])
            for symbol in ["chart.line.uptrend.xyaxis", "bitcoinsign.circle.fill", "building.columns.fill", "creditcard.fill"] {
                assertTrue(financeSymbols.contains(symbol), "Finance & Markets should include \(symbol)")
            }
            assertEqual(OrbitalSymbols.label(forSymbol: "chart.line.uptrend.xyaxis"), "Stocks & Trading")

            func symbols(matching query: String) -> Set<String> {
                Set(OrbitalSymbols.filteredFolderIconCategories(matching: query).flatMap { $0.presets.map(\.symbolName) })
            }
            assertTrue(symbols(matching: "crypto").isSuperset(of: ["bitcoinsign.circle.fill", "wallet.bifold.fill"]))
            assertTrue(symbols(matching: "Stock").contains("chart.line.uptrend.xyaxis"), "Search is case-insensitive")
            assertTrue(symbols(matching: "ethereum").contains("bitcoinsign.circle.fill"))
            assertTrue(symbols(matching: "finance").isSuperset(of: financeSymbols), "A matching category title keeps all its icons")
            assertTrue(OrbitalSymbols.filteredFolderIconCategories(matching: "zzzz-no-match").isEmpty)
            assertEqual(OrbitalSymbols.filteredFolderIconCategories(matching: "  ").count, OrbitalSymbols.folderIconCategories.count)

            // A symbol listed twice would give folders using it an ambiguous colour and label.
            let all = OrbitalSymbols.allFolderIconPresets.map(\.symbolName)
            let duplicates = Dictionary(grouping: all, by: { $0 }).filter { $0.value.count > 1 }.keys.sorted()
            assertEqual(duplicates, [], "Each symbol must appear once")
        }

        runner.test("LauncherPanel & LauncherRadialView render cleanly, enforce circular hit-testing, and respect motion modes") {
            let dir = URL(fileURLWithPath: baseTmp, isDirectory: true).appendingPathComponent("panel-\(UUID().uuidString.prefix(6))", isDirectory: true)
            let store = ConfigurationStore(configDirectory: dir)
            let appService = ApplicationService()
            let cache = IconCache(applicationService: appService, configStore: store)
            let engine = RingLayoutEngine()
            let cfg = ConfigurationStore.makeStarterConfiguration()

            let layout = engine.layout(
                page: cfg.root,
                appearance: cfg.appearance,
                availableBounds: CGRect(x: 0, y: 0, width: 1440, height: 900)
            )
            let wc = LauncherWindowController()
            wc.radialView.frame = CGRect(origin: .zero, size: layout.panelSize)
            wc.radialView.render(
                layout: layout,
                page: cfg.root,
                appearance: cfg.appearance,
                showTooltips: true,
                isAtRoot: true,
                iconCache: cache,
                applicationService: appService
            )

            // At Root, center is an open transparent hole routing to outside-click dismissal (no close button)
            let rootCenterHit = wc.radialView.hitTest(layout.center)
            assertTrue(rootCenterHit === wc.radialView, "Root center hole should route to dismissal handler")

            // Transparent corner outside circular disc also routes to outside-click dismissal
            let cornerHit = wc.radialView.hitTest(CGPoint(x: 2, y: 2))
            assertTrue(cornerHit === wc.radialView, "Transparent corner outside disc should route to outside-click handler")

            // Inside a folder, center displays the Back button
            wc.radialView.render(
                layout: layout,
                page: cfg.root,
                appearance: cfg.appearance,
                showTooltips: true,
                isAtRoot: false,
                iconCache: cache,
                applicationService: appService
            )
            let folderCenterHit = wc.radialView.hitTest(layout.center)
            assertTrue(folderCenterHit != nil && folderCenterHit !== wc.radialView, "Folder center point should hit the Back button")

            // Verify disabled motion mode completes immediately without hanging
            var openCompleted = false
            wc.radialView.animateOpen(motion: .disabled) { openCompleted = true }
            assertTrue(openCompleted)

            var closeCompleted = false
            wc.radialView.animateClose(motion: .disabled) { closeCompleted = true }
            assertTrue(closeCompleted)

            wc.teardown()
        }

        runner.test("warmed-up layout + radial view render latency stays well under 100 ms across 50 open/close cycles") {
            let dir = URL(fileURLWithPath: baseTmp, isDirectory: true).appendingPathComponent("perf-\(UUID().uuidString.prefix(6))", isDirectory: true)
            let store = ConfigurationStore(configDirectory: dir)
            let appService = ApplicationService()
            let cache = IconCache(applicationService: appService, configStore: store)
            let engine = RingLayoutEngine()
            let cfg = ConfigurationStore.makeStarterConfiguration()
            cache.prewarm(page: cfg.root)

            let wc = LauncherWindowController()
            let screenBounds = CGRect(x: 0, y: 0, width: 1440, height: 900)

            var maxMs: Double = 0
            var totalMs: Double = 0
            let iterations = 50
            for _ in 0..<iterations {
                let start = ProcessInfo.processInfo.systemUptime
                let layout = engine.layout(page: cfg.root, appearance: cfg.appearance, availableBounds: screenBounds)
                wc.radialView.frame = CGRect(origin: .zero, size: layout.panelSize)
                wc.radialView.render(
                    layout: layout,
                    page: cfg.root,
                    appearance: cfg.appearance,
                    showTooltips: true,
                    isAtRoot: true,
                    iconCache: cache,
                    applicationService: appService
                )
                wc.radialView.animateOpen(motion: .disabled) {}
                wc.radialView.animateClose(motion: .disabled) {}
                wc.radialView.prepareForHiddenState()
                let elapsedMs = (ProcessInfo.processInfo.systemUptime - start) * 1000.0
                totalMs += elapsedMs
                maxMs = max(maxMs, elapsedMs)
            }
            let avgMs = totalMs / Double(iterations)
            print(String(format: "    [Perf] 50 warmed open/render/close cycles: avg=%.2f ms, max=%.2f ms", avgMs, maxMs))
            assertTrue(avgMs < 100.0, "Expected average warmed render latency < 100 ms, got \(avgMs) ms")
            assertTrue(maxMs < 100.0, "Expected max warmed render latency < 100 ms, got \(maxMs) ms")
            wc.teardown()
        }

        runner.test("OrbitalAppModel persists ring/folder edits, enforces cycle safety, and reloads cleanly") {
            let dir = URL(fileURLWithPath: baseTmp, isDirectory: true).appendingPathComponent("model-\(UUID().uuidString.prefix(6))", isDirectory: true)
            let store = ConfigurationStore(configDirectory: dir)
            let report = store.load()
            let appService = ApplicationService()
            let cache = IconCache(applicationService: appService, configStore: store)
            let hk = HotkeyManager()
            let login = LoginItemService()
            let model = OrbitalAppModel(
                loadReport: report,
                configStore: store,
                hotkeyManager: hk,
                loginItemService: login,
                applicationService: appService,
                iconCache: cache,
                layoutEngine: RingLayoutEngine()
            )

            let rootID = model.configuration.root.id
            let initialRingCount = model.configuration.root.rings.count
            model.addRing(toPage: rootID)
            assertEqual(model.configuration.root.rings.count, initialRingCount + 1)

            let secondRingID = model.configuration.root.rings.last!.id
            let folderID = model.addFolder(named: "Work", symbolName: "hammer.fill", toRing: secondRingID, onPage: rootID)
            assertTrue(folderID != nil)

            // Moving Work folder into itself must fail cleanly and populate lastErrorMessage
            let workItem = model.configuration.root.rings.last!.items.last!
            model.moveItem(itemID: workItem.id, intoFolderPage: folderID!)
            assertTrue(model.lastErrorMessage != nil, "Cycle move should report an error message")

            // Reload from disk and confirm changes persisted atomically
            let reloaded = store.load()
            assertFalse(reloaded.recoveredFromCorruption)
            assertEqual(reloaded.configuration.root.rings.count, initialRingCount + 1)
            assertTrue(FolderNavigator.findPage(id: folderID!, in: reloaded.configuration.root) != nil)
            hk.unregisterAll()
        }
    }
}
