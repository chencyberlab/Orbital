import AppKit
import CoreGraphics
import Darwin
import Foundation

/// Regression tests for the side-widget review: straight connected joins, ring-item hit testing under the wing,
/// telemetry resource hygiene (mach port refs, background reads, stop/deinit), cheap live updates,
/// accessibility, memory-pressure purging, and bounded on-disk recovery backups.
@MainActor
func runWidgetHardeningTests() async {
    let runner = TestRunner.shared

    let baseTmp = ProcessInfo.processInfo.environment["ORBITAL_TEST_TMPDIR"]
        ?? FileManager.default.temporaryDirectory.path

    func makeTempDir(_ label: String) -> URL {
        let dir = URL(fileURLWithPath: baseTmp, isDirectory: true)
            .appendingPathComponent("widgets-hardening-\(label)-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    func makeApps(_ count: Int, prefix: String) -> [OrbitalItem] {
        (0..<count).map { i in
            .application(name: "\(prefix) \(i)", bundleIdentifier: nil, path: "/Applications/OrbitalHardening-\(prefix)-\(i).app")
        }
    }

    func enabledWidgets(_ kinds: [WidgetKind], style: WidgetPanelStyle = .connected) -> WidgetConfiguration {
        WidgetConfiguration(enabled: true, placement: .right, style: style, panelWidth: .standard, items: kinds.map { WidgetItem(kind: $0) })
    }

    func allSubviews(of view: NSView) -> [NSView] {
        view.subviews + view.subviews.flatMap { allSubviews(of: $0) }
    }

    let screen = CGRect(x: 0, y: 0, width: 1512, height: 982)

    await runner.suiteAsync("Side Widgets: Hardening, Performance & Resource Hygiene") {
        runner.test("connected wing joins the ring with straight edges (no curved neck) on both sides") {
            let engine = RingLayoutEngine()
            let page = OrbitalPage(name: "Root", rings: [OrbitalRing(name: "Inner", items: makeApps(12, prefix: "App"))])
            let ring = engine.layout(page: page, appearance: .default, availableBounds: screen)
            // A short panel (single clock row) is well inside the ring's height, so the join is visible.
            let widgets = enabledWidgets([.clock])
            for side in [WidgetHorizontalSide.right, .left] {
                guard let wing = WidgetWingLayout.compute(ringLayout: ring, widgets: widgets, side: side) else {
                    TestRunner.shared.recordFailure("Expected wing for \(side)")
                    continue
                }
                assertTrue(wing.wingFrame.height < wing.outerDiscRadius * 2, "Test premise: panel shorter than the ring")
                let path = wing.outerSilhouettePath()
                // Just outside the ring but inside the neck gap: the panel's straight top/bottom edges continue there.
                let neckX = side == .right
                    ? wing.discCenter.x + wing.outerDiscRadius + wing.neckGap * 0.5
                    : wing.discCenter.x - wing.outerDiscRadius - wing.neckGap * 0.5
                assertTrue(path.contains(CGPoint(x: neckX, y: wing.wingFrame.minY + 2)), "Straight top edge runs into the ring (\(side))")
                assertTrue(path.contains(CGPoint(x: neckX, y: wing.wingFrame.maxY - 2)), "Straight bottom edge runs into the ring (\(side))")
                assertFalse(path.contains(CGPoint(x: neckX, y: wing.wingFrame.minY - 3)), "Nothing bulges above the panel edge (\(side))")
                assertFalse(path.contains(CGPoint(x: neckX, y: wing.wingFrame.maxY + 3)), "Nothing bulges below the panel edge (\(side))")
                // Hit testing agrees with the drawn silhouette, and the neck counts as widget area.
                let neckPoint = CGPoint(x: neckX, y: wing.wingFrame.midY)
                assertTrue(wing.contains(point: neckPoint, holeRadius: 30, isAtRoot: true))
                assertTrue(wing.isPointInWidgetArea(neckPoint))
                assertFalse(wing.isPointInWidgetArea(wing.discCenter))
            }
        }

        runner.test("orbiting wing follows the ring with an even see-through gap on both sides") {
            let engine = RingLayoutEngine()
            let page = OrbitalPage(name: "Root", rings: [OrbitalRing(name: "Inner", items: makeApps(12, prefix: "App"))])
            let ring = engine.layout(page: page, appearance: .default, availableBounds: screen)
            let widgets = enabledWidgets([.battery, .system, .storage, .network], style: .orbiting)
            for side in [WidgetHorizontalSide.right, .left] {
                guard let wing = WidgetWingLayout.compute(ringLayout: ring, widgets: widgets, side: side) else {
                    TestRunner.shared.recordFailure("Expected wing for \(side)")
                    continue
                }
                assertEqual(wing.neckGap, WidgetWingLayout.orbitingGap)
                assertTrue(wing.wingFrame.height < wing.outerDiscRadius * 2, "Test premise: panel shorter than the ring")
                let outer = wing.outerSilhouettePath()
                let gapRadius = wing.outerDiscRadius + wing.neckGap * 0.5
                let panelRadius = wing.outerDiscRadius + wing.neckGap + 4
                let towardPanel: CGFloat = side == .right ? 1 : -1
                // Sample along the panel's curved edge, staying clear of the rounded tips at its top and bottom.
                let halfSpan = wing.wingFrame.height * 0.5 - WidgetWingLayout.orbitingJoinRadius - 6
                for dy in stride(from: -halfSpan, through: halfSpan, by: halfSpan / 4) {
                    let y = wing.wingFrame.midY + dy
                    let gapPoint = CGPoint(x: wing.discCenter.x + towardPanel * sqrt(gapRadius * gapRadius - pow(y - wing.discCenter.y, 2)), y: y)
                    let panelPoint = CGPoint(x: wing.discCenter.x + towardPanel * sqrt(panelRadius * panelRadius - pow(y - wing.discCenter.y, 2)), y: y)
                    assertFalse(outer.contains(gapPoint), "Gap is see-through at dy=\(Int(dy)) (\(side))")
                    assertFalse(wing.contains(point: gapPoint, holeRadius: 30, isAtRoot: true), "Clicks in the gap are outside (\(side))")
                    assertFalse(wing.isPointInWidgetArea(gapPoint))
                    assertTrue(outer.contains(panelPoint), "Panel starts just past the gap at dy=\(Int(dy)) (\(side))")
                    assertTrue(wing.contains(point: panelPoint, holeRadius: 30, isAtRoot: true), "Hit testing matches the drawn edge (\(side))")
                    assertTrue(wing.isPointInWidgetArea(panelPoint))
                }
                // Widget rows never sit in (or past) the gap.
                for row in wing.rows {
                    for corner in [CGPoint(x: row.frame.minX, y: row.frame.minY), CGPoint(x: row.frame.maxX, y: row.frame.minY),
                                   CGPoint(x: row.frame.minX, y: row.frame.maxY), CGPoint(x: row.frame.maxX, y: row.frame.maxY)] {
                        let distance = hypot(corner.x - wing.discCenter.x, corner.y - wing.discCenter.y)
                        assertTrue(distance > wing.orbitingCutRadius + 4, "Row \(row.item.kind) clears the gap (\(side))")
                    }
                }
                // The inset border path keeps the same gap.
                assertFalse(wing.outerSilhouettePath(inset: 0.5).contains(
                    CGPoint(x: wing.discCenter.x + towardPanel * gapRadius, y: wing.discCenter.y)
                ))
            }
        }

        runner.test("orbiting wing outlines stay cheap enough for the live Settings preview") {
            let engine = RingLayoutEngine()
            let page = OrbitalPage(name: "Root", rings: [OrbitalRing(name: "Inner", items: makeApps(12, prefix: "App"))])
            let ring = engine.layout(page: page, appearance: .default, availableBounds: screen)
            guard let wing = WidgetWingLayout.compute(
                ringLayout: ring,
                widgets: enabledWidgets([.battery, .system, .storage, .network, .clock], style: .orbiting),
                side: .right
            ) else {
                TestRunner.shared.recordFailure("Expected wing")
                return
            }
            let iterations = 40
            let start = CFAbsoluteTimeGetCurrent()
            for _ in 0..<iterations {
                _ = wing.donutSilhouettePath(holeRadius: 40)
                _ = wing.outerSilhouettePath(inset: 0.5)
            }
            let avgMs = (CFAbsoluteTimeGetCurrent() - start) * 1000 / Double(iterations)
            print(String(format: "    [Perf] orbiting outline (donut + border): avg=%.2f ms", avgMs))
            assertTrue(avgMs < 8, "Orbiting outline took \(avgMs) ms")
        }

        runner.test("orbiting style round-trips, and configs from older or newer versions still load") {
            var cfg = WidgetConfiguration.default
            cfg.style = .orbiting
            let decoded = try JSONDecoder().decode(WidgetConfiguration.self, from: JSONEncoder().encode(cfg))
            assertEqual(decoded.style, .orbiting)
            let unknown = try JSONDecoder().decode(WidgetConfiguration.self, from: Data(#"{"style": "spiral"}"#.utf8))
            assertEqual(unknown.style, .connected, "An unknown style falls back to the default")
            assertEqual(WidgetPanelStyle.allCases, [.connected, .orbiting, .floating], "Settings picker order")
        }

        runner.test("usage bars and traffic arrows read the right levels") {
            func cpu(_ usage: Double?, load: Double = 0, cores: Int = 8) -> CPUTelemetry {
                CPUTelemetry(usagePercent: usage, userPercent: nil, systemPercent: nil, activeCores: cores, loadAverage1m: load)
            }
            assertApproxEqual(CGFloat(WidgetTelemetryFormatter.cpuFraction(cpu(14))), 0.14, accuracy: 0.0001)
            assertEqual(WidgetTelemetryFormatter.cpuFraction(cpu(140)), 1)
            assertApproxEqual(CGFloat(WidgetTelemetryFormatter.cpuFraction(cpu(nil, load: 2, cores: 8))), 0.25, accuracy: 0.0001,
                              "Falls back to load per core before the first usage sample")

            let level = WidgetTelemetryFormatter.networkActivityLevel
            assertEqual(level(nil), 0, "Not measured yet: arrows stay idle")
            assertEqual(level(229), 0, "Background chatter (a few hundred B/s) reads as idle")
            let rates: [Double] = [1_000, 10_000, 100_000, 1_000_000, 10_000_000]
            let levels = rates.map { level($0) }
            assertTrue(levels.allSatisfy { $0 >= 0.15 && $0 <= 1 }, "\(levels)")
            assertTrue(zip(levels, levels.dropFirst()).allSatisfy { $0 < $1 }, "More traffic is always brighter: \(levels)")
            assertEqual(level(1_000_000_000), 1)
        }

        runner.test("ring bounds reserve room for the side panel only when widgets are visible") {
            let off = WidgetWingLayout.ringBounds(forScreenVisibleFrame: screen, widgets: .default)
            assertEqual(off, screen, "Widgets off: the ring keeps the whole screen")

            let on = enabledWidgets([.battery])
            let reserved = WidgetWingLayout.ringBounds(forScreenVisibleFrame: screen, widgets: on)
            assertApproxEqual(reserved.width, screen.width - WidgetWingLayout.connectedNeckGap - on.panelWidth.pointWidth)
            assertEqual(reserved.height, screen.height)

            let tiny = WidgetWingLayout.ringBounds(forScreenVisibleFrame: CGRect(x: 0, y: 0, width: 300, height: 300), widgets: on)
            assertEqual(tiny.width, 240, "Never squeezes the ring below a usable minimum")
        }

        runner.test("with widgets on, clicks on ring icons reach the icon (wing never swallows them), even without magnetic selection") {
            let store = ConfigurationStore(configDirectory: makeTempDir("hit"))
            let appService = ApplicationService()
            let cache = IconCache(applicationService: appService, configStore: store)
            let page = OrbitalPage(name: "Root", rings: [OrbitalRing(name: "Inner", items: makeApps(8, prefix: "Hit"))])
            let layout = RingLayoutEngine().layout(page: page, appearance: .default, availableBounds: screen)
            let widgets = enabledWidgets([.battery, .system, .quickControls])
            guard let wing = WidgetWingLayout.compute(ringLayout: layout, widgets: widgets, side: .right) else {
                TestRunner.shared.recordFailure("Expected wing layout")
                return
            }
            let wc = LauncherWindowController()
            defer { wc.teardown() }
            let rv = wc.radialView
            rv.frame = CGRect(origin: .zero, size: wing.composedSize)
            rv.render(layout: layout, page: page, appearance: .default, showTooltips: true, isAtRoot: true,
                      iconCache: cache, applicationService: appService, magneticSelection: false,
                      widgets: widgets, wingLayout: wing, telemetry: .placeholder)

            let item = layout.rings[0].items[0]
            let itemPoint = CGPoint(x: wing.discOrigin.x + item.center.x, y: wing.discOrigin.y + item.center.y)
            let hit = rv.hitTest(rv.convert(itemPoint, to: rv.superview))
            assertTrue(hit?.superview === rv.activePageContainerForTesting, "Icon hit-test must land on the ring item view, got \(String(describing: hit))")

            // The wing itself is transparent to clicks; only its rows take them.
            let wingView = rv.widgetWingViewForTesting
            let gapBetweenRows = CGPoint(x: wing.rows[0].frame.midX, y: (wing.rows[0].frame.maxY + wing.rows[1].frame.minY) * 0.5)
            let gapHit = rv.hitTest(rv.convert(gapBetweenRows, to: rv.superview))
            assertFalse(gapHit === wingView, "Empty wing space must not be captured by the wing container view")
            let rowHit = rv.hitTest(rv.convert(CGPoint(x: wing.rows[0].frame.midX, y: wing.rows[0].frame.midY), to: rv.superview))
            assertTrue(rowHit != nil && rowHit !== rv && rowHit !== wingView, "Widget rows remain clickable")
        }

        runner.test("ring pages contain no NSControl subviews (AppKit leaks a KVO dependency per inserted control)") {
            let store = ConfigurationStore(configDirectory: makeTempDir("controls"))
            let appService = ApplicationService()
            let cache = IconCache(applicationService: appService, configStore: store)
            let page = OrbitalPage(name: "Root", rings: [OrbitalRing(name: "Inner", items: makeApps(6, prefix: "Ctl"))])
            let layout = RingLayoutEngine().layout(page: page, appearance: .default, availableBounds: screen)
            let wc = LauncherWindowController()
            defer { wc.teardown() }
            wc.radialView.frame = CGRect(origin: .zero, size: layout.panelSize)
            wc.radialView.render(layout: layout, page: page, appearance: .default, showTooltips: true, isAtRoot: true,
                                 iconCache: cache, applicationService: appService)
            let container = wc.radialView.activePageContainerForTesting
            assertEqual(container.subviews.count, 6)
            let controls = allSubviews(of: container).filter { $0 is NSControl }
            assertTrue(controls.isEmpty, "Page containers are rebuilt on every open/transition; icons must be layer-drawn, found \(controls)")
        }

        runner.test("widget rows are reused across telemetry ticks and re-renders, and rebuilt only when the widget list changes") {
            let store = ConfigurationStore(configDirectory: makeTempDir("reuse"))
            let appService = ApplicationService()
            let cache = IconCache(applicationService: appService, configStore: store)
            let page = OrbitalPage(name: "Root", rings: [OrbitalRing(name: "Inner", items: makeApps(6, prefix: "Reuse"))])
            let layout = RingLayoutEngine().layout(page: page, appearance: .default, availableBounds: screen)
            var widgets = enabledWidgets([.battery, .network, .audio, .uptime, .quickControls])
            guard let wing = WidgetWingLayout.compute(ringLayout: layout, widgets: widgets, side: .right) else {
                TestRunner.shared.recordFailure("Expected wing layout")
                return
            }
            let wc = LauncherWindowController()
            defer { wc.teardown() }
            let rv = wc.radialView
            rv.frame = CGRect(origin: .zero, size: wing.composedSize)
            @MainActor func render(_ w: WidgetConfiguration, _ wingLayout: WidgetWingLayout) {
                rv.render(layout: layout, page: page, appearance: .default, showTooltips: true, isAtRoot: true,
                          iconCache: cache, applicationService: appService, widgets: w, wingLayout: wingLayout, telemetry: .placeholder)
            }
            render(widgets, wing)
            let wingView = rv.widgetWingViewForTesting
            let firstRow = wingView.rowViewForTesting(at: 0)
            assertEqual(wingView.rowCountForTesting, 5)

            // Many live ticks with changing values: same row objects, bounded symbol cache.
            let service = SystemWidgetTelemetryService()
            for _ in 0..<40 {
                rv.updateWidgetTelemetry(service.sampleNow(for: [.battery, .network, .audio, .uptime, .quickControls]))
            }
            let symbolCount = WidgetSymbolCache.countForTesting
            for _ in 0..<40 {
                rv.updateWidgetTelemetry(service.sampleNow(for: [.battery, .network, .audio, .uptime, .quickControls]))
            }
            assertEqual(WidgetSymbolCache.countForTesting, symbolCount, "Live ticks reuse cached symbol images")
            assertTrue(wingView.rowViewForTesting(at: 0) === firstRow, "Telemetry ticks never rebuild rows")

            render(widgets, wing)
            assertTrue(wingView.rowViewForTesting(at: 0) === firstRow, "Re-opening with the same widgets reuses rows")
            assertTrue(rv.hasCachedWidgetMaskForTesting, "Unchanged geometry reuses the rendered vibrancy mask")

            widgets.items.insert(WidgetItem(kind: .clock), at: 0)
            guard let wing2 = WidgetWingLayout.compute(ringLayout: layout, widgets: widgets, side: .right) else { return }
            render(widgets, wing2)
            assertEqual(wingView.rowCountForTesting, 6)
            assertFalse(wingView.rowViewForTesting(at: 0) === firstRow, "Changing the widget list rebuilds rows")
        }

        runner.test("glass backdrop masks are single 8-bit alpha bitmaps with the right shape and orientation") {
            /// Alpha (0...255) at pixel (x, y), with y counted from the top row.
            func alpha(_ image: CGImage, _ x: Int, _ y: Int) -> UInt8? {
                guard let data = image.dataProvider?.data, let bytes = CFDataGetBytePtr(data) else { return nil }
                return bytes[y * image.bytesPerRow + x]
            }
            @MainActor func bitmap(_ image: NSImage) -> CGImage? {
                image.cgImage(forProposedRect: nil, context: nil, hints: nil)
            }

            let scale = AlphaMask.renderScale
            assertTrue(scale >= 1 && scale <= 3, "Render scale is clamped to a real backing scale")

            // Unified (widget-wing) mask: the path arrives in flipped coordinates, so a band at flipped y 0...10
            // must cover the TOP rows of the bitmap.
            let band = CGPath(rect: CGRect(x: 0, y: 0, width: 100, height: 10), transform: nil)
            let unified = LauncherRadialView.makeUnifiedMaskImage(size: CGSize(width: 100, height: 60), flippedPath: band, scale: 2)
            assertEqual(unified.representations.count, 1, "One fixed bitmap, never re-rasterised per display")
            assertEqual(unified.size, NSSize(width: 100, height: 60))
            guard let u = bitmap(unified) else {
                TestRunner.shared.recordFailure("Unified mask has no bitmap")
                return
            }
            assertEqual(u.width, 200)
            assertEqual(u.height, 120)
            assertEqual(u.bitsPerPixel, 8, "Alpha-only: 1 byte per pixel instead of 4 (or 8 on HDR displays)")
            assertTrue(u.colorSpace == nil, "Coverage only, no colour channels")
            assertEqual(alpha(u, 100, 5), 255, "Top band is covered")
            assertEqual(alpha(u, 100, 110), 0, "Bottom is clear")

            // Donut mask (folder pages): ring covered, centre hole and corners clear.
            let donut = LauncherRadialView.makeDonutMaskImage(outerDiameter: 100, holeRadius: 20, scale: 2)
            guard let d = bitmap(donut) else {
                TestRunner.shared.recordFailure("Donut mask has no bitmap")
                return
            }
            assertEqual(d.width, 200)
            assertEqual(d.bitsPerPixel, 8)
            assertEqual(alpha(d, 100, 100), 0, "Centre hole is clear")
            assertEqual(alpha(d, 100, 30), 255, "Ring is covered")
            assertEqual(alpha(d, 3, 3), 0, "Corners outside the disc are clear")
        }

        runner.test("widget rows support VoiceOver press, and the Sound row works as an adjustable slider") {
            let store = ConfigurationStore(configDirectory: makeTempDir("ax"))
            let appService = ApplicationService()
            let cache = IconCache(applicationService: appService, configStore: store)
            let page = OrbitalPage(name: "Root", rings: [OrbitalRing(name: "Inner", items: makeApps(4, prefix: "Ax"))])
            let layout = RingLayoutEngine().layout(page: page, appearance: .default, availableBounds: screen)
            let widgets = enabledWidgets([.battery, .audio])
            guard let wing = WidgetWingLayout.compute(ringLayout: layout, widgets: widgets, side: .right) else { return }
            let wc = LauncherWindowController()
            defer { wc.teardown() }
            let rv = wc.radialView
            rv.frame = CGRect(origin: .zero, size: wing.composedSize)
            var actions: [WidgetAction] = []
            rv.onWidgetAction = { actions.append($0) }
            rv.render(layout: layout, page: page, appearance: .default, showTooltips: true, isAtRoot: true,
                      iconCache: cache, applicationService: appService, widgets: widgets, wingLayout: wing, telemetry: .placeholder)

            let wingView = rv.widgetWingViewForTesting
            assertTrue(wingView.rowViewForTesting(at: 0)?.accessibilityPerformPress() == true)
            assertEqual(actions.last, .openSystemSettings(.battery))

            guard let soundRow = wingView.rowViewForTesting(at: 1) else {
                TestRunner.shared.recordFailure("Expected sound row")
                return
            }
            assertEqual(soundRow.accessibilityRole(), .slider)
            assertEqual(soundRow.accessibilityValue() as? String, "65%", "Placeholder volume 0.65 is exposed as the slider value")
            assertTrue(soundRow.accessibilityPerformIncrement())
            if case .setAudioVolume(let v) = actions.last {
                assertApproxEqual(CGFloat(v), 0.65 + 1.0 / 16.0, accuracy: 0.001)
            } else {
                TestRunner.shared.recordFailure("Increment should request a volume change, got \(String(describing: actions.last))")
            }
            assertTrue(soundRow.accessibilityPerformDecrement())
            if case .setAudioVolume(let v) = actions.last {
                assertApproxEqual(CGFloat(v), 0.65 - 1.0 / 16.0, accuracy: 0.001)
            } else {
                TestRunner.shared.recordFailure("Decrement should request a volume change")
            }
            assertTrue(soundRow.accessibilityPerformPress())
            assertEqual(actions.last, .toggleAudioMute)
        }

        await runner.testAsync("telemetry never leaks mach host-port references and stops cleanly on stop and on release") {
            func hostPortRefs() -> mach_port_urefs_t {
                let host = mach_host_self()
                var refs: mach_port_urefs_t = 0
                mach_port_get_refs(mach_task_self_, host, MACH_PORT_RIGHT_SEND, &refs)
                mach_port_deallocate(mach_task_self_, host)
                return refs
            }
            let service = SystemWidgetTelemetryService()
            _ = service.sampleNow(for: [.system, .cpu, .memory])
            let before = hostPortRefs()
            for _ in 0..<200 {
                _ = service.sampleNow(for: [.system, .cpu, .memory])
            }
            let after = hostPortRefs()
            assertEqual(after, before, "CPU/RAM sampling must not take a new host-port reference per sample")

            let baseline = SystemWidgetTelemetryService.activeMonitoringSessionCount
            service.startMonitoring(for: [.clock], interval: .milliseconds(50)) { _ in }
            assertEqual(SystemWidgetTelemetryService.activeMonitoringSessionCount, baseline + 1)
            service.startMonitoring(for: [.clock], interval: .milliseconds(50)) { _ in }
            assertEqual(SystemWidgetTelemetryService.activeMonitoringSessionCount, baseline + 1, "Restarting never double-counts")
            service.stopMonitoring()
            assertEqual(SystemWidgetTelemetryService.activeMonitoringSessionCount, baseline)

            // A service released while monitoring (e.g. a Settings preview torn down) stops its loop and balances the count.
            var ticks = 0
            var transient: SystemWidgetTelemetryService? = SystemWidgetTelemetryService()
            transient?.startMonitoring(for: [.clock], interval: .milliseconds(40)) { _ in ticks += 1 }
            assertEqual(SystemWidgetTelemetryService.activeMonitoringSessionCount, baseline + 1)
            transient = nil
            assertEqual(SystemWidgetTelemetryService.activeMonitoringSessionCount, baseline, "Releasing the service ends its session")
            let ticksAtRelease = ticks
            try await Task.sleep(for: .milliseconds(150))
            assertEqual(ticks, ticksAtRelease, "No callbacks after the service is released")
        }

        await runner.testAsync("prewarm moves slow first reads off the main thread; warm ticks and cached storage are cheap") {
            let service = SystemWidgetTelemetryService()
            let kinds = Set(WidgetKind.allCases)
            service.prewarm(for: kinds)
            // Let the background warm-up finish (in the app this happens at launch, long before the first hotkey).
            try await Task.sleep(for: .milliseconds(600))

            var worstMs = 0.0
            for _ in 0..<5 {
                try await Task.sleep(for: .milliseconds(30)) // let the run loop turn, like real ticks
                let start = ProcessInfo.processInfo.systemUptime
                let snap = service.sampleNow(for: kinds)
                worstMs = max(worstMs, (ProcessInfo.processInfo.systemUptime - start) * 1000)
                assertTrue(snap.storage.totalBytes > 0, "Storage comes from the prewarmed cache")
                assertTrue(snap.uptime.runningAppCount > 0, "At least one regular app (e.g. Finder) is running")
            }
            print(String(format: "    [Perf] warm full telemetry tick (all widgets): worst %.2f ms", worstMs))
            assertTrue(worstMs < 25, "A warm all-widget tick must stay far below a frame budget, got \(worstMs) ms")

            let cachedStart = ProcessInfo.processInfo.systemUptime
            for _ in 0..<20 { _ = service.sampleNow(for: [.storage]) }
            let cachedAvgMs = (ProcessInfo.processInfo.systemUptime - cachedStart) * 1000 / 20
            assertTrue(cachedAvgMs < 1.0, "Storage is served from cache between background refreshes, got \(cachedAvgMs) ms")
        }

        runner.test("memory-pressure purge drops rebuildable widget caches while the launcher is hidden") {
            let store = ConfigurationStore(configDirectory: makeTempDir("purge"))
            let appService = ApplicationService()
            var config = OrbitalConfiguration()
            config.root.rings[0].items = makeApps(4, prefix: "Purge")
            config.widgets = enabledWidgets([.battery, .network, .quickControls])
            let controller = LauncherController(
                configuration: config,
                layoutEngine: RingLayoutEngine(),
                iconCache: IconCache(applicationService: appService, configStore: store),
                applicationService: appService
            )
            defer { controller.teardown() }
            _ = WidgetSymbolCache.image("cpu", pointSize: 19, weight: .regular)
            assertTrue(WidgetSymbolCache.countForTesting > 0)
            assertFalse(controller.isTelemetryMonitoringForTesting, "Nothing is sampled while the launcher is hidden")
            controller.purgeCachesForMemoryPressure()
            assertEqual(WidgetSymbolCache.countForTesting, 0)
        }

        runner.test("widget config: retired accent-glow key is ignored and Restore Default Widgets keeps layout choices") {
            let json = #"{"enabled": true, "style": "floating", "showAccentGlow": true, "items": [{"kind": "clock"}]}"#
            let decoded = try JSONDecoder().decode(WidgetConfiguration.self, from: Data(json.utf8))
            assertTrue(decoded.enabled)
            assertEqual(decoded.style, .floating)
            assertEqual(decoded.items.map(\.kind), [.clock])
            let encoded = String(decoding: try JSONEncoder().encode(decoded), as: UTF8.self)
            assertFalse(encoded.contains("showAccentGlow"), "Retired key is not written back")

            let store = ConfigurationStore(configDirectory: makeTempDir("restore"))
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
            model.setWidgetsEnabled(true)
            model.mutateConfiguration(actionName: "Customise") { cfg in
                cfg.widgets.style = .floating
                cfg.widgets.placement = .left
                cfg.widgets.panelWidth = .wide
                cfg.widgets.items = [WidgetItem(kind: .clock)]
            }
            model.resetWidgetsToStarterSet()
            let w = model.configuration.widgets
            assertEqual(w.items.map(\.kind), WidgetConfiguration.starterItems.map(\.kind))
            assertTrue(w.enabled)
            assertEqual(w.style, .floating, "Restoring the widget list keeps the chosen style")
            assertEqual(w.placement, .left)
            assertEqual(w.panelWidth, .wide)
        }

        runner.test("automatic recovery backups are capped so the config folder cannot grow without bound") {
            let dir = makeTempDir("backups")
            let store = ConfigurationStore(configDirectory: dir)
            let configURL = dir.appendingPathComponent("config.json")
            for _ in 0..<(ConfigurationStore.maxRecoveryBackupsPerKind + 4) {
                try Data("{ definitely not json".utf8).write(to: configURL)
                let report = store.load()
                assertTrue(report.recoveredFromCorruption)
            }
            let names = try FileManager.default.contentsOfDirectory(atPath: dir.path)
            let corrupted = names.filter { $0.hasPrefix("config.corrupted-") }
            assertEqual(corrupted.count, ConfigurationStore.maxRecoveryBackupsPerKind, "Only the newest recovery copies are kept: \(names)")
        }
    }
}
