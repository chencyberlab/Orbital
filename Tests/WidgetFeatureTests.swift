import AppKit
import CoreGraphics
import Foundation

@MainActor
func runWidgetFeatureTests() async {
    let runner = TestRunner.shared

    let baseTmp = ProcessInfo.processInfo.environment["ORBITAL_TEST_TMPDIR"]
        ?? FileManager.default.temporaryDirectory.path

    func makeTempDir(_ label: String) -> URL {
        let dir = URL(fileURLWithPath: baseTmp, isDirectory: true)
            .appendingPathComponent("widgets-\(label)-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    func makeApps(_ count: Int, prefix: String) -> [OrbitalItem] {
        (0..<count).map { i in
            .application(name: "\(prefix) \(i)", bundleIdentifier: nil, path: "/Applications/OrbitalWidgetTest-\(prefix)-\(i).app")
        }
    }

    await runner.suiteAsync("Side Widgets: Config, Geometry, Telemetry & Launcher Integration") {
        runner.test("WidgetConfiguration defaults off, decodes legacy configs, and ignores unknown future widget kinds") {
            let defaults = WidgetConfiguration.default
            assertFalse(defaults.enabled, "Side widgets must be optional and off by default")
            assertFalse(defaults.isEffectivelyVisible)
            assertEqual(defaults.items.map(\.kind), [.battery, .system, .storage, .quickControls])
            assertEqual(defaults.placement, .auto)
            assertEqual(defaults.style, .connected)

            // Legacy OrbitalConfiguration JSON without a `widgets` key still decodes cleanly.
            let legacyJSON = """
            {
              "schemaVersion": 1,
              "root": {
                "id": "11111111-1111-4111-8111-111111111111",
                "name": "Root",
                "rings": []
              }
            }
            """
            let legacyConfig = try JSONDecoder().decode(OrbitalConfiguration.self, from: Data(legacyJSON.utf8))
            assertEqual(legacyConfig.widgets, .default)

            // Future unknown placement/style/kind never fail decoding.
            let futureJSON = """
            {
              "enabled": true,
              "placement": "top",
              "style": "hologram",
              "panelWidth": "ultra",
              "items": [
                { "id": "22222222-2222-4222-8222-222222222222", "kind": "battery" },
                { "id": "33333333-3333-4333-8333-333333333333", "kind": "quantumFluxCapacitor" },
                { "id": "44444444-4444-4444-8444-444444444444", "kind": "network" }
              ]
            }
            """
            let decoded = try JSONDecoder().decode(WidgetConfiguration.self, from: Data(futureJSON.utf8))
            assertTrue(decoded.enabled)
            assertEqual(decoded.placement, .auto)
            assertEqual(decoded.style, .connected)
            assertEqual(decoded.panelWidth, .standard)
            assertEqual(decoded.items.map(\.kind), [.battery, .network])

            // Round-trip preserves custom values.
            var custom = WidgetConfiguration(
                enabled: true,
                placement: .left,
                style: .floating,
                panelWidth: .wide,
                items: [WidgetItem(kind: .clock), WidgetItem(kind: .network), WidgetItem(kind: .audio)]
            )
            custom.items[0].id = UUID(uuidString: "55555555-5555-4555-8555-555555555555")!
            let roundTrip = try JSONDecoder().decode(WidgetConfiguration.self, from: JSONEncoder().encode(custom))
            assertEqual(roundTrip, custom)
        }

        runner.test("validator and repair enforce unique widget IDs and maximum widget count") {
            let dupID = UUID()
            var dupConfig = OrbitalConfiguration()
            dupConfig.widgets.enabled = true
            dupConfig.widgets.items = [
                WidgetItem(id: dupID, kind: .battery),
                WidgetItem(id: dupID, kind: .storage)
            ]
            assertThrows(ConfigurationValidationError.self, "Duplicate widget ID must fail validation") {
                try ConfigurationValidator.validate(dupConfig)
            }

            let (repairedDup, dupNotes) = ConfigurationRepair.repair(dupConfig)
            assertFalse(dupNotes.isEmpty)
            try ConfigurationValidator.validate(repairedDup)
            assertEqual(Set(repairedDup.widgets.items.map(\.id)).count, 2)

            var oversized = OrbitalConfiguration()
            oversized.widgets.enabled = true
            oversized.widgets.items = (0..<(WidgetConfiguration.maxWidgetCount + 3)).map { idx in
                WidgetItem(kind: WidgetKind.allCases[idx % WidgetKind.allCases.count])
            }
            assertThrows(ConfigurationValidationError.self, "Excessive widget count must fail validation") {
                try ConfigurationValidator.validate(oversized)
            }

            let (repairedSize, sizeNotes) = ConfigurationRepair.repair(oversized)
            assertFalse(sizeNotes.isEmpty)
            assertEqual(repairedSize.widgets.items.count, WidgetConfiguration.maxWidgetCount)
            try ConfigurationValidator.validate(repairedSize)
        }

        runner.test("WidgetWingLayout anchors ring center on cursor, auto-flips near right edge, and builds valid silhouette paths") {
            let engine = RingLayoutEngine()
            let page = OrbitalPage(name: "Root", rings: [OrbitalRing(name: "Inner", items: makeApps(8, prefix: "App"))])
            let screen = CGRect(x: 0, y: 0, width: 1512, height: 982)
            let ringLayout = engine.layout(page: page, appearance: .default, availableBounds: screen)

            // Disabled or empty widgets return nil.
            assertEqual(WidgetWingLayout.compute(ringLayout: ringLayout, widgets: .default, side: .right), nil)
            let enabledEmpty = WidgetConfiguration(enabled: true, items: [])
            assertEqual(WidgetWingLayout.compute(ringLayout: ringLayout, widgets: enabledEmpty, side: .right), nil)

            var widgets = WidgetConfiguration.default
            widgets.enabled = true

            // Auto placement prefers right when room exists, and flips left near the right screen edge.
            let centerSide = WidgetWingLayout.resolveSide(
                placement: .auto,
                anchorPoint: CGPoint(x: 700, y: 500),
                ringLayout: ringLayout,
                widgets: widgets,
                usableScreenFrame: screen
            )
            assertEqual(centerSide, .right)

            let rightEdgeSide = WidgetWingLayout.resolveSide(
                placement: .auto,
                anchorPoint: CGPoint(x: 1380, y: 500),
                ringLayout: ringLayout,
                widgets: widgets,
                usableScreenFrame: screen
            )
            assertEqual(rightEdgeSide, .left, "Auto placement flips wing to the left when cursor is near right edge")

            for style in WidgetPanelStyle.allCases {
                for side in [WidgetHorizontalSide.right, .left] {
                    widgets.style = style
                    guard let wing = WidgetWingLayout.compute(ringLayout: ringLayout, widgets: widgets, side: side) else {
                        TestRunner.shared.recordFailure("Expected non-nil wing layout for \(style)/\(side)")
                        continue
                    }

                    // Every widget row lies strictly inside wingFrame and does not overlap siblings.
                    for i in wing.rows.indices {
                        let r = wing.rows[i].frame
                        assertTrue(wing.wingFrame.contains(r), "Row \(i) must fit inside wingFrame for \(style)/\(side)")
                        if i + 1 < wing.rows.count {
                            assertTrue(r.maxY < wing.rows[i + 1].frame.minY, "Adjacent widget rows must not overlap")
                        }
                    }

                    // Silhouette path containment: ring annulus = inside, center hole = outside, wing row = inside, outer corner = outside.
                    let holeRadius: CGFloat = 32
                    let donutPath = wing.donutSilhouettePath(holeRadius: holeRadius)
                    let annulusPoint = CGPoint(x: wing.discCenter.x, y: wing.discCenter.y - (holeRadius + wing.outerDiscRadius) * 0.5)
                    let wingCenterPoint = CGPoint(x: wing.wingFrame.midX, y: wing.wingFrame.midY)
                    let cornerOutsidePoint = CGPoint(
                        x: side == .right ? wing.composedSize.width - 2 : 2,
                        y: 2
                    )

                    assertTrue(donutPath.contains(annulusPoint, using: .evenOdd), "Ring annulus inside (evenOdd) \(style)/\(side)")
                    assertTrue(donutPath.contains(annulusPoint, using: .winding), "Ring annulus inside (winding) \(style)/\(side)")
                    assertFalse(donutPath.contains(wing.discCenter, using: .evenOdd), "Center hole excluded (evenOdd) \(style)/\(side)")
                    assertFalse(donutPath.contains(wing.discCenter, using: .winding), "Center hole excluded (winding shadow) \(style)/\(side)")
                    assertTrue(donutPath.contains(wingCenterPoint, using: .evenOdd), "Wing center inside (evenOdd) \(style)/\(side)")
                    assertTrue(donutPath.contains(wingCenterPoint, using: .winding), "Wing center inside (winding) \(style)/\(side)")
                    assertTrue(wing.contains(point: wingCenterPoint, holeRadius: holeRadius, isAtRoot: true))
                    assertFalse(wing.contains(point: wing.discCenter, holeRadius: holeRadius, isAtRoot: true))
                    assertFalse(wing.contains(point: cornerOutsidePoint, holeRadius: holeRadius, isAtRoot: true))

                    // Cursor anchoring puts the MAIN RING center directly on the cursor!
                    let cursor = CGPoint(x: 750, y: 500)
                    let origin = WidgetWingLayout.clampedComposedPanelOrigin(
                        wingLayout: wing,
                        anchorPoint: cursor,
                        usableScreenFrame: screen,
                        positionMode: .cursor
                    )
                    let ringScreenCenterX = origin.x + wing.discCenter.x
                    let ringScreenCenterY = origin.y + (wing.composedSize.height - wing.discCenter.y)
                    assertApproxEqual(ringScreenCenterX, cursor.x, accuracy: 1.0, "Ring X stays centered on cursor (\(side))")
                    assertApproxEqual(ringScreenCenterY, cursor.y, accuracy: 1.0, "Ring Y stays centered on cursor (\(side))")

                    // Negative multi-display coordinates clamp cleanly.
                    let leftMonitor = CGRect(x: -1920, y: -200, width: 1920, height: 1080)
                    let clampedNeg = WidgetWingLayout.clampedComposedPanelOrigin(
                        wingLayout: wing,
                        anchorPoint: CGPoint(x: -1910, y: 870),
                        usableScreenFrame: leftMonitor,
                        positionMode: .cursor
                    )
                    assertTrue(clampedNeg.x >= leftMonitor.minX && clampedNeg.x + wing.composedSize.width <= leftMonitor.maxX)
                    assertTrue(clampedNeg.y >= leftMonitor.minY && clampedNeg.y + wing.composedSize.height <= leftMonitor.maxY)
                }
            }
        }

        await runner.testAsync("SystemWidgetTelemetryService samples live macOS metrics cleanly and stops polling when closed") {
            assertEqual(WidgetTelemetryFormatter.formatNetworkSpeed(0), "0 B/s")
            assertEqual(WidgetTelemetryFormatter.formatNetworkSpeed(850), "850 B/s")
            assertEqual(WidgetTelemetryFormatter.formatNetworkSpeed(45_200), "45.2 KB/s")
            assertEqual(WidgetTelemetryFormatter.formatNetworkSpeed(12_400_000), "12.4 MB/s")
            assertEqual(WidgetTelemetryFormatter.formatTimeRemaining(minutes: 135), "2h 15m")
            assertEqual(WidgetTelemetryFormatter.formatTimeRemaining(minutes: 42), "42m")
            assertEqual(WidgetTelemetryFormatter.formatUptime(3 * 86400 + 5 * 3600), "3d 5h")
            assertEqual(WidgetTelemetryFormatter.formatMemoryBytes(16 * 1_073_741_824), "16.0 GB")
            assertEqual(WidgetTelemetryFormatter.formatByteCapacity(312_000_000_000), "312 GB")
            assertEqual(WidgetTelemetryFormatter.formatByteCapacity(994_660_000_000), "1 TB")
            assertEqual(WidgetTelemetryFormatter.formatByteCapacity(2_000_000_000_000), "2 TB")
            assertEqual(WidgetTelemetryFormatter.formatByteCapacity(512_000_000), "512 MB")

            let desktopBat = BatteryTelemetry.unavailable
            assertTrue(WidgetTelemetryFormatter.batterySubtitle(for: desktopBat).contains("AC Power"))

            let service = SystemWidgetTelemetryService()
            let start = ProcessInfo.processInfo.systemUptime
            let snap = service.sampleNow()
            let elapsedMs = (ProcessInfo.processInfo.systemUptime - start) * 1000
            // Cold read without prewarm (includes one-time CoreAudio start-up); the app prewarms in the background.
            print(String(format: "    [Perf] cold first telemetry sample (no prewarm): %.2f ms (RAM %.0f%%, cores=%d)", elapsedMs, snap.memory.usagePercent, snap.cpu.activeCores))
            assertTrue(snap.memory.totalBytes > 0, "Total physical memory must be positive")
            assertTrue(snap.storage.totalBytes > 0, "Startup disk total capacity must be positive")
            assertTrue(snap.cpu.activeCores > 0, "Active processor count must be positive")
            assertTrue(snap.uptime.uptimeSeconds > 0, "System uptime must be positive")

            var receivedCount = 0
            service.startMonitoring(for: [.battery, .system, .storage, .network], interval: .milliseconds(500)) { _ in
                receivedCount += 1
            }
            assertTrue(service.isMonitoring)
            assertEqual(receivedCount, 1, "startMonitoring delivers an immediate Frame-0 snapshot")
            try await Task.sleep(for: .milliseconds(300))
            assertTrue(receivedCount >= 2, "Quick delta sample populates CPU/Network shortly after open")

            service.stopMonitoring()
            assertFalse(service.isMonitoring, "stopMonitoring immediately halts background sampling")
            let countAtStop = receivedCount
            try await Task.sleep(for: .milliseconds(250))
            assertEqual(receivedCount, countAtStop, "No updates fire after stopMonitoring")
        }

        runner.test("LauncherRadialView renders side widgets, isolates wing hover from magnetic ring selection, and transitions folders cleanly") {
            let store = ConfigurationStore(configDirectory: makeTempDir("radial-wing"))
            let appService = ApplicationService()
            let cache = IconCache(applicationService: appService, configStore: store)
            let engine = RingLayoutEngine()
            let screen = CGRect(x: 0, y: 0, width: 1512, height: 982)

            let folder = OrbitalPage(name: "Tools", rings: [OrbitalRing(name: "Inner", items: makeApps(3, prefix: "Tool"))])
            let root = OrbitalPage(name: "Root", rings: [
                OrbitalRing(name: "Inner", items: makeApps(7, prefix: "App") + [.folder(page: folder)])
            ])
            let rootLayout = engine.layout(page: root, appearance: .default, availableBounds: screen)
            let folderLayout = engine.layout(page: folder, appearance: .default, availableBounds: screen)

            var widgets = WidgetConfiguration.default
            widgets.enabled = true
            guard let wing = WidgetWingLayout.compute(ringLayout: rootLayout, widgets: widgets, side: .right) else {
                TestRunner.shared.recordFailure("Expected wing layout")
                return
            }

            let wc = LauncherWindowController()
            defer { wc.teardown() }
            let rv = wc.radialView
            rv.frame = CGRect(origin: .zero, size: wing.composedSize)
            rv.render(
                layout: rootLayout,
                page: root,
                appearance: .default,
                showTooltips: true,
                isAtRoot: true,
                iconCache: cache,
                applicationService: appService,
                magneticSelection: true,
                widgets: widgets,
                wingLayout: wing,
                telemetry: .placeholder
            )
            assertTrue(rv.isWidgetWingVisibleForTesting, "Widget wing view should be visible")

            // Hovering an item on the ring targets it; hovering inside the widget wing clears magnetic target.
            let firstItemCenterInRoot = CGPoint(
                x: wing.discOrigin.x + rootLayout.rings[0].items[0].center.x,
                y: wing.discOrigin.y + rootLayout.rings[0].items[0].center.y
            )
            rv.updateHover(atPagePoint: firstItemCenterInRoot)
            assertEqual(rv.hoveredItemIDForTesting, rootLayout.rings[0].items[0].itemID)

            let wingMid = CGPoint(x: wing.wingFrame.midX, y: wing.wingFrame.midY)
            rv.updateHover(atPagePoint: wingMid)
            assertEqual(rv.hoveredItemIDForTesting, nil, "Hovering inside the widget wing must not highlight a ring item")

            // Hit-testing inside the wing returns a widget subview (not `rv` click-outside), while the center hole returns `rv`.
            let wingHitPoint = rv.convert(wingMid, to: rv.superview)
            let wingHit = rv.hitTest(wingHitPoint)
            assertTrue(wingHit != nil && wingHit !== rv, "Widget wing hitTest should land on widget subview")

            let holeHitPoint = rv.convert(wing.discCenter, to: rv.superview)
            let holeHit = rv.hitTest(holeHitPoint)
            assertTrue(holeHit === rv, "Open center hole at Root should route to click-outside dismissal")

            // Folder transition keeps outgoing & incoming pages aligned on the new wing's discCenter.
            guard let folderWing = WidgetWingLayout.compute(ringLayout: folderLayout, widgets: widgets, side: .right) else {
                TestRunner.shared.recordFailure("Expected folder wing layout")
                return
            }
            rv.animateFolderTransition(
                to: folderLayout,
                page: folder,
                appearance: .default,
                showTooltips: true,
                isAtRoot: false,
                direction: .forward,
                motion: .full,
                iconCache: cache,
                applicationService: appService,
                widgets: widgets,
                wingLayout: folderWing,
                telemetry: .placeholder
            ) {}
            if let outgoing = rv.outgoingPageContainersForTesting.first {
                let outCenter = rv.convert(CGPoint(x: outgoing.bounds.midX, y: outgoing.bounds.midY), from: outgoing)
                let inCenter = rv.convert(
                    CGPoint(x: rv.activePageContainerForTesting.bounds.midX, y: rv.activePageContainerForTesting.bounds.midY),
                    from: rv.activePageContainerForTesting
                )
                assertApproxEqual(outCenter.x, inCenter.x, accuracy: 1.0, "Outgoing and incoming pages share disc X during transition")
                assertApproxEqual(outCenter.y, inCenter.y, accuracy: 1.0, "Outgoing and incoming pages share disc Y during transition")
            } else {
                TestRunner.shared.recordFailure("Expected outgoing page container during folder transition")
            }
        }

        runner.test("OrbitalAppModel widget edits persist cleanly and support Undo/Redo") {
            let store = ConfigurationStore(configDirectory: makeTempDir("model-widgets"))
            let appService = ApplicationService()
            let hotkeys = HotkeyManager()
            defer { hotkeys.unregisterAll() }
            let model = OrbitalAppModel(
                loadReport: store.load(),
                configStore: store,
                hotkeyManager: hotkeys,
                loginItemService: LoginItemService(),
                applicationService: appService,
                iconCache: IconCache(applicationService: appService, configStore: store),
                layoutEngine: RingLayoutEngine()
            )
            model.undoManager.groupsByEvent = false

            assertFalse(model.configuration.widgets.enabled)
            model.setWidgetsEnabled(true)
            assertTrue(model.configuration.widgets.enabled)
            assertTrue(store.load().configuration.widgets.enabled, "Enabled state persists to disk")

            let initialCount = model.configuration.widgets.items.count
            model.addWidget(.network)
            assertEqual(model.configuration.widgets.items.count, initialCount + 1)
            assertEqual(model.configuration.widgets.items.last?.kind, .network)

            let addedID = model.configuration.widgets.items.last!.id
            model.moveWidget(id: addedID, by: -1)
            assertEqual(model.configuration.widgets.items[initialCount - 1].id, addedID)

            model.undoManager.undo()
            assertEqual(model.configuration.widgets.items.last?.id, addedID, "Undo restores previous widget order")
            model.undoManager.undo()
            assertEqual(model.configuration.widgets.items.count, initialCount, "Undo removes added widget")
            model.undoManager.redo()
            assertEqual(model.configuration.widgets.items.count, initialCount + 1, "Redo re-adds widget")

            model.removeWidget(id: addedID)
            assertEqual(model.configuration.widgets.items.count, initialCount)
        }
    }
}
