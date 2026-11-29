import CoreGraphics
import Foundation

@MainActor
func runRingLayoutEngineTests() {
    let runner = TestRunner.shared
    let engine = RingLayoutEngine()
    let standardScreen = CGRect(x: 0, y: 0, width: 1440, height: 900)

    func makeApps(_ count: Int, prefix: String = "App") -> [OrbitalItem] {
        (0..<count).map { idx in
            OrbitalItem.application(
                name: "\(prefix) \(idx)",
                bundleIdentifier: "local.test.\(prefix.lowercased()).\(idx)",
                path: "/Applications/\(prefix)\(idx).app"
            )
        }
    }

    runner.suite("RingLayoutEngine") {
        runner.test("empty page and empty ring produce valid centered bounds with no overlaps") {
            let emptyPage = OrbitalPage(name: "Root", rings: [OrbitalRing(name: "Empty Ring", items: [])])
            let result = engine.layout(page: emptyPage, appearance: .default, availableBounds: standardScreen)
            assertEqual(result.fitStatus, .fits)
            assertEqual(result.rings.count, 1)
            assertEqual(result.rings[0].items.count, 0)
            assertTrue(result.panelSize.width > 120)
            assertEqual(result.panelSize.width, result.panelSize.height)
            assertEqual(RingLayoutEngine.verifyNoOverlaps(result), [])
        }

        runner.test("single item defaults to top (12 o'clock)") {
            let page = OrbitalPage(name: "Root", rings: [OrbitalRing(name: "Inner", items: makeApps(1))])
            let result = engine.layout(page: page, appearance: .default, availableBounds: standardScreen)
            assertEqual(result.fitStatus, .fits)
            let item = result.rings[0].items[0]
            assertApproxEqual(item.center.x, result.center.x, accuracy: 0.01, "x should align with center")
            assertApproxEqual(item.center.y, result.center.y - result.rings[0].radius, accuracy: 0.01, "y should be directly above center")
            assertEqual(RingLayoutEngine.verifyNoOverlaps(result), [])
        }

        runner.test("four items distribute evenly clockwise starting at top") {
            let page = OrbitalPage(name: "Root", rings: [OrbitalRing(name: "Inner", items: makeApps(4))])
            let result = engine.layout(page: page, appearance: .default, availableBounds: standardScreen)
            let ring = result.rings[0]
            let r = ring.radius
            let c = result.center

            // 0: top, 1: right, 2: bottom, 3: left
            assertApproxEqual(ring.items[0].center.x, c.x, accuracy: 0.05)
            assertApproxEqual(ring.items[0].center.y, c.y - r, accuracy: 0.05)

            assertApproxEqual(ring.items[1].center.x, c.x + r, accuracy: 0.05)
            assertApproxEqual(ring.items[1].center.y, c.y, accuracy: 0.05)

            assertApproxEqual(ring.items[2].center.x, c.x, accuracy: 0.05)
            assertApproxEqual(ring.items[2].center.y, c.y + r, accuracy: 0.05)

            assertApproxEqual(ring.items[3].center.x, c.x - r, accuracy: 0.05)
            assertApproxEqual(ring.items[3].center.y, c.y, accuracy: 0.05)
            assertEqual(RingLayoutEngine.verifyNoOverlaps(result), [])
        }

        runner.test("odd, even, and dense item counts never overlap including hover scale") {
            for count in [1, 2, 3, 5, 6, 7, 8, 11, 14, 18] {
                let page = OrbitalPage(name: "Root", rings: [OrbitalRing(name: "Ring", items: makeApps(count))])
                let result = engine.layout(page: page, appearance: .default, availableBounds: standardScreen)
                let violations = RingLayoutEngine.verifyNoOverlaps(result)
                assertEqual(violations, [], "Count \(count) had overlap violations")
                assertEqual(result.rings[0].items.count, count)
            }
        }

        runner.test("multiple concentric rings maintain strict inner-to-outer clearance") {
            let page = OrbitalPage(
                name: "Root",
                rings: [
                    OrbitalRing(name: "Inner", items: makeApps(5, prefix: "Inner")),
                    OrbitalRing(name: "Middle", items: makeApps(10, prefix: "Mid")),
                    OrbitalRing(name: "Outer", items: makeApps(15, prefix: "Out"))
                ]
            )
            let result = engine.layout(page: page, appearance: .default, availableBounds: standardScreen)
            assertEqual(result.rings.count, 3)
            assertTrue(result.rings[0].outerBoundRadius < result.rings[1].innerBoundRadius)
            assertTrue(result.rings[1].outerBoundRadius < result.rings[2].innerBoundRadius)
            assertEqual(RingLayoutEngine.verifyNoOverlaps(result), [])
        }

        runner.test("manual radius override smaller than non-overlap minimum is safely raised with warning") {
            let ring = OrbitalRing(name: "Inner", items: makeApps(8), radiusOverride: 40)
            let page = OrbitalPage(name: "Root", rings: [ring])
            let result = engine.layout(page: page, appearance: .default, availableBounds: standardScreen)
            assertTrue(result.rings[0].radius > 40)
            assertFalse(result.warnings.isEmpty, "Expected warning when clamping unsafe manual radius")
            assertEqual(RingLayoutEngine.verifyNoOverlaps(result), [])
        }

        runner.test("bounded auto-fit scales down smoothly on smaller display without overlap") {
            let page = OrbitalPage(
                name: "Root",
                rings: [
                    OrbitalRing(name: "Inner", items: makeApps(6, prefix: "I")),
                    OrbitalRing(name: "Middle", items: makeApps(12, prefix: "M")),
                    OrbitalRing(name: "Outer", items: makeApps(16, prefix: "O"))
                ]
            )
            var roomyAppearance = AppearanceConfiguration.default
            roomyAppearance.iconSize = 68
            roomyAppearance.ringSpacing = 24
            let full = engine.layout(page: page, appearance: roomyAppearance, availableBounds: CGRect(x: 0, y: 0, width: 2560, height: 1440))
            assertEqual(full.fitStatus, .fits)
            // Pick a display strictly smaller than full-scale panel size, yet big enough for minimum floor
            let compactSide = max(560, full.panelSize.width * 0.78)
            let smallDisplay = CGRect(x: 0, y: 0, width: compactSide + 120, height: compactSide)
            let result = engine.layout(page: page, appearance: roomyAppearance, availableBounds: smallDisplay)
            switch result.fitStatus {
            case .adjustedToFit(let scale, _):
                assertTrue(scale < 1.0 && scale > 0.0, "Expected bounded scale factor, got \(scale)")
            default:
                TestRunner.shared.recordFailure("Expected adjustedToFit on compact display, got \(result.fitStatus)")
            }
            assertTrue(result.panelSize.width <= smallDisplay.height - RingLayoutEngine.screenEdgeMargin * 2 + 1)
            for ring in result.rings {
                assertTrue(ring.effectiveIconSize >= RingLayoutEngine.minimumUsableIconSize - 0.01)
            }
            assertEqual(RingLayoutEngine.verifyNoOverlaps(result), [])
        }

        runner.test("impossible density on tiny display returns cannotFit without overlap or sub-minimum icons") {
            let page = OrbitalPage(
                name: "Overloaded",
                rings: (0..<8).map { i in
                    OrbitalRing(name: "Ring \(i)", items: makeApps(16, prefix: "R\(i)"))
                }
            )
            let tinyDisplay = CGRect(x: 0, y: 0, width: 640, height: 480)
            let result = engine.layout(page: page, appearance: .default, availableBounds: tinyDisplay)
            if case .cannotFit(let reason) = result.fitStatus {
                assertFalse(reason.isEmpty)
            } else {
                TestRunner.shared.recordFailure("Expected cannotFit for impossible density, got \(result.fitStatus)")
            }
            for ring in result.rings {
                assertTrue(ring.effectiveIconSize >= RingLayoutEngine.minimumUsableIconSize - 0.01)
            }
            assertEqual(RingLayoutEngine.verifyNoOverlaps(result), [])
        }

        runner.test("screen clamping handles corners, edges, displayCenter mode, and negative display origins") {
            let panelSize = CGSize(width: 300, height: 300)
            let leftNegativeScreen = CGRect(x: -1920, y: -120, width: 1920, height: 1080)

            // Cursor near top-left corner of negative-origin monitor
            let topLeftOrigin = RingLayoutEngine.clampedPanelOrigin(
                panelSize: panelSize,
                anchorPoint: CGPoint(x: -1910, y: 950),
                usableScreenFrame: leftNegativeScreen,
                positionMode: .cursor
            )
            assertEqual(topLeftOrigin.x, -1920)
            assertEqual(topLeftOrigin.y, leftNegativeScreen.maxY - panelSize.height)

            // Cursor near bottom-right corner
            let bottomRightOrigin = RingLayoutEngine.clampedPanelOrigin(
                panelSize: panelSize,
                anchorPoint: CGPoint(x: -10, y: -110),
                usableScreenFrame: leftNegativeScreen,
                positionMode: .cursor
            )
            assertEqual(bottomRightOrigin.x, leftNegativeScreen.maxX - panelSize.width)
            assertEqual(bottomRightOrigin.y, leftNegativeScreen.minY)

            // Display center mode ignores cursor
            let centered = RingLayoutEngine.clampedPanelOrigin(
                panelSize: panelSize,
                anchorPoint: CGPoint(x: -1900, y: -100),
                usableScreenFrame: leftNegativeScreen,
                positionMode: .displayCenter
            )
            assertEqual(centered.x, (leftNegativeScreen.midX - panelSize.width * 0.5).rounded())
            assertEqual(centered.y, (leftNegativeScreen.midY - panelSize.height * 0.5).rounded())
        }

        runner.test("unflippedAppKitPoint reflects vertically across panel height") {
            let flipped = CGPoint(x: 120, y: 40)
            let appKit = RingLayoutEngine.unflippedAppKitPoint(flipped, panelHeight: 300)
            assertEqual(appKit, CGPoint(x: 120, y: 260))
        }
    }
}
