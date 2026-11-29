import AppKit
import Foundation

@MainActor
func runLauncherInteractionTests() {
    let runner = TestRunner.shared

    let baseTmp = ProcessInfo.processInfo.environment["ORBITAL_TEST_TMPDIR"]
        ?? FileManager.default.temporaryDirectory.path

    func makeApps(_ count: Int, prefix: String) -> [OrbitalItem] {
        // No bundle identifier: resolves as "missing" instantly without touching LaunchServices.
        (0..<count).map { i in
            OrbitalItem.application(name: "\(prefix) \(i)", bundleIdentifier: nil, path: "/Applications/OrbitalTest-\(prefix)-\(i).app")
        }
    }

    func makeServices(_ label: String) -> (ApplicationService, IconCache) {
        let dir = URL(fileURLWithPath: baseTmp, isDirectory: true)
            .appendingPathComponent("\(label)-\(UUID().uuidString.prefix(6))", isDirectory: true)
        let store = ConfigurationStore(configDirectory: dir)
        let appService = ApplicationService()
        return (appService, IconCache(applicationService: appService, configStore: store))
    }

    runner.suite("Launcher Interaction & Geometry") {
        runner.test("main menu provides standard Edit and Window key equivalents for Settings text fields") {
            let menu = MainMenuBuilder.makeMainMenu(
                target: nil,
                aboutAction: #selector(NSApplication.orderFrontStandardAboutPanel(_:)),
                settingsAction: #selector(NSApplication.orderFrontStandardAboutPanel(_:))
            )
            let allItems = menu.items.compactMap(\.submenu).flatMap(\.items)
            let item: (String) -> NSMenuItem? = { selector in
                allItems.first { $0.action == Selector(selector) }
            }
            let expected: [(String, String, NSEvent.ModifierFlags)] = [
                ("copy:", "c", [.command]),
                ("paste:", "v", [.command]),
                ("cut:", "x", [.command]),
                ("selectAll:", "a", [.command]),
                ("undo:", "z", [.command]),
                ("redo:", "z", [.command, .shift]),
                ("performClose:", "w", [.command]),
                ("terminate:", "q", [.command])
            ]
            for (selector, key, modifiers) in expected {
                guard let found = item(selector) else {
                    TestRunner.shared.recordFailure("Main menu is missing an item for \(selector)")
                    continue
                }
                assertEqual(found.keyEquivalent, key, "Key equivalent for \(selector)")
                assertEqual(found.keyEquivalentModifierMask, modifiers, "Modifiers for \(selector)")
            }
        }

        runner.test("folder transition keeps both pages centred on the disc and never shrinks the window mid-session") {
            let (appService, cache) = makeServices("transition")
            let engine = RingLayoutEngine()
            let screen = CGRect(x: 0, y: 0, width: 1728, height: 1080)

            let folderPage = OrbitalPage(name: "Small Folder", rings: [OrbitalRing(name: "Inner", items: makeApps(3, prefix: "Folder"))])
            let bigRoot = OrbitalPage(name: "Root", rings: [
                OrbitalRing(name: "Inner", items: makeApps(5, prefix: "Inner") + [.folder(page: folderPage)]),
                OrbitalRing(name: "Outer", items: makeApps(12, prefix: "Outer"))
            ])
            let bigLayout = engine.layout(page: bigRoot, appearance: .default, availableBounds: screen)
            let smallLayout = engine.layout(page: folderPage, appearance: .default, availableBounds: screen)
            assertTrue(bigLayout.panelSize.width > smallLayout.panelSize.width + 50, "Fixture pages must differ in size")

            let wc = LauncherWindowController()
            let rv = wc.radialView
            rv.frame = CGRect(origin: .zero, size: bigLayout.panelSize)
            rv.render(layout: bigLayout, page: bigRoot, appearance: .default, showTooltips: true,
                      isAtRoot: true, iconCache: cache, applicationService: appService)

            wc.updatePanelGeometryForFolderTransition(layout: smallLayout, positionMode: .cursor)
            assertEqual(rv.frame.size, bigLayout.panelSize, "Panel must not shrink while the larger outgoing page animates")

            rv.animateFolderTransition(
                to: smallLayout, page: folderPage, appearance: .default, showTooltips: true, isAtRoot: false,
                direction: .forward, motion: .full, iconCache: cache, applicationService: appService
            ) {}

            let viewCenter = CGPoint(x: rv.bounds.midX, y: rv.bounds.midY)
            let centerInRadialView: (NSView) -> CGPoint = { view in
                rv.convert(CGPoint(x: view.bounds.midX, y: view.bounds.midY), from: view)
            }
            guard let outgoing = rv.outgoingPageContainersForTesting.first else {
                TestRunner.shared.recordFailure("Expected an outgoing page container during the transition")
                return
            }
            let outCenter = centerInRadialView(outgoing)
            let inCenter = centerInRadialView(rv.activePageContainerForTesting)
            assertApproxEqual(outCenter.x, viewCenter.x, accuracy: 1, "Outgoing page x centre")
            assertApproxEqual(outCenter.y, viewCenter.y, accuracy: 1, "Outgoing page y centre")
            assertApproxEqual(inCenter.x, viewCenter.x, accuracy: 1, "Incoming page x centre")
            assertApproxEqual(inCenter.y, viewCenter.y, accuracy: 1, "Incoming page y centre")

            // Hit-testing follows the centred disc: the folder's back button sits at the view centre.
            let centerInSuperview = rv.convert(viewCenter, to: rv.superview)
            let centerHit = rv.hitTest(centerInSuperview)
            assertTrue(centerHit != nil && centerHit !== rv, "Back button should be hit at the centred disc centre")

            // Next session sizes the panel to fit; the disc re-centres inside the smaller view.
            rv.frame = CGRect(origin: .zero, size: smallLayout.panelSize)
            let fittedCenter = centerInRadialView(rv.activePageContainerForTesting)
            assertApproxEqual(fittedCenter.x, smallLayout.panelSize.width * 0.5, accuracy: 1)
            assertApproxEqual(fittedCenter.y, smallLayout.panelSize.height * 0.5, accuracy: 1)
            wc.teardown()
        }

        runner.test("strict hover resolves to one circular item; magnetic hover picks the nearest item instead of a dead zone") {
            let (appService, cache) = makeServices("hover")
            let engine = RingLayoutEngine()
            let page = OrbitalPage(name: "Root", rings: [OrbitalRing(name: "Inner", items: makeApps(12, prefix: "Dense"))])
            let layout = engine.layout(page: page, appearance: .default, availableBounds: CGRect(x: 0, y: 0, width: 1728, height: 1080))

            let wc = LauncherWindowController()
            let rv = wc.radialView
            rv.frame = CGRect(origin: .zero, size: layout.panelSize)
            rv.render(layout: layout, page: page, appearance: .default, showTooltips: true,
                      isAtRoot: true, iconCache: cache, applicationService: appService, magneticSelection: false)

            let items = layout.rings[0].items
            // Centre of an item hovers exactly that item.
            rv.updateHover(atPagePoint: items[3].center)
            assertEqual(rv.hoveredItemIDForTesting, items[3].itemID)

            // Find a point inside two neighbours' square frames but outside both circles.
            var cornerPoint: CGPoint?
            var cornerPair: (ItemLayout, ItemLayout)?
            outer: for i in 0..<items.count {
                for j in (i + 1)..<items.count {
                    let a = items[i], b = items[j]
                    let overlap = a.hitFrame.intersection(b.hitFrame)
                    guard !overlap.isNull, overlap.width > 1, overlap.height > 1 else { continue }
                    for step in 0...20 {
                        let t = CGFloat(step) / 20
                        let p = CGPoint(x: overlap.minX + overlap.width * t, y: overlap.minY + overlap.height * t)
                        let inA = hypot(p.x - a.center.x, p.y - a.center.y) <= a.hitFrame.width * 0.5
                        let inB = hypot(p.x - b.center.x, p.y - b.center.y) <= b.hitFrame.width * 0.5
                        if !inA && !inB {
                            cornerPoint = p
                            cornerPair = (a, b)
                            break outer
                        }
                    }
                }
            }
            guard let cornerPoint else {
                TestRunner.shared.recordFailure("Fixture should contain overlapping square frames for 12 items")
                return
            }
            rv.updateHover(atPagePoint: cornerPoint)
            assertEqual(rv.hoveredItemIDForTesting, nil, "Strict mode: square-corner overlap must not highlight either item")

            // Magnetic mode: the same gap targets whichever neighbour is closer — no dead zone, never both.
            rv.render(layout: layout, page: page, appearance: .default, showTooltips: true,
                      isAtRoot: true, iconCache: cache, applicationService: appService, magneticSelection: true)
            rv.updateHover(atPagePoint: cornerPoint)
            if let (a, b) = cornerPair {
                let nearer = hypot(cornerPoint.x - a.center.x, cornerPoint.y - a.center.y)
                    <= hypot(cornerPoint.x - b.center.x, cornerPoint.y - b.center.y) ? a : b
                assertEqual(rv.hoveredItemIDForTesting, nearer.itemID, "Magnetic mode targets the nearer neighbour")
            }
            // The open centre hole and the area outside the disc never target an item.
            rv.updateHover(atPagePoint: layout.center)
            assertEqual(rv.hoveredItemIDForTesting, nil, "Centre hole stays empty")
            rv.updateHover(atPagePoint: CGPoint(x: 1, y: 1))
            assertEqual(rv.hoveredItemIDForTesting, nil, "Outside the disc stays empty")

            // Moving from one item directly to its neighbour leaves exactly the neighbour hovered.
            rv.updateHover(atPagePoint: items[0].center)
            rv.updateHover(atPagePoint: items[1].center)
            assertEqual(rv.hoveredItemIDForTesting, items[1].itemID)
            wc.teardown()
        }

        runner.test("resolving an uninstalled app with a bundle ID is fast (no /Applications scan fallback)") {
            let appService = ApplicationService()
            let missing = ApplicationReference(
                name: "Uninstalled",
                bundleIdentifier: "local.orbital.tests.definitely-uninstalled",
                path: "/Applications/OrbitalUninstalled999.app"
            )
            _ = appService.resolve(missing)
            let iterations = 20
            let start = ProcessInfo.processInfo.systemUptime
            for _ in 0..<iterations {
                assertFalse(appService.resolve(missing).isAvailable)
            }
            let avgMs = (ProcessInfo.processInfo.systemUptime - start) * 1000 / Double(iterations)
            print(String(format: "    [Perf] missing-app resolve: avg=%.3f ms", avgMs))
            // LaunchServices-only lookup measures ~0.005 ms; the old /Applications scan fallback measured
            // ~4 ms per call with a warm bundle cache and ~25 ms cold.
            assertTrue(avgMs < 1, "Expected missing-app resolution < 1 ms, got \(avgMs) ms")
        }
    }
}
