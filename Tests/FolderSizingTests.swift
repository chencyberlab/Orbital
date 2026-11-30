import CoreGraphics
import Foundation

/// Appearance ▸ Folder Size: "Match Main Ring" opens folders at the main ring's size (rings on the main ring's
/// tracks), while folders needing more room still grow and nothing ever fits worse than "Fit Contents".
@MainActor
func runFolderSizingTests() {
    let runner = TestRunner.shared
    let engine = RingLayoutEngine()
    let screen = CGRect(x: 0, y: 0, width: 1512, height: 982)

    func apps(_ count: Int, _ prefix: String) -> [OrbitalItem] {
        (0..<count).map { .application(name: "\(prefix) \($0)", bundleIdentifier: nil, path: "/Applications/FolderSizing-\(prefix)-\($0).app") }
    }

    func appearance(_ sizing: FolderSizing) -> AppearanceConfiguration {
        var a = AppearanceConfiguration.default
        a.folderSizing = sizing
        return a
    }

    /// Adjacent items on every ring keep at least their hover footprint apart (no overlap, even when hovered).
    func assertNoOverlap(_ layout: PageLayoutResult, _ label: String) {
        for ring in layout.rings where ring.items.count >= 2 {
            for i in ring.items.indices {
                let a = ring.items[i].center
                let b = ring.items[(i + 1) % ring.items.count].center
                assertTrue(hypot(a.x - b.x, a.y - b.y) + 0.5 >= ring.hoverFootprintDiameter, "\(label): items on ring \(ring.ringIndex) overlap")
            }
        }
        for (inner, outer) in zip(layout.rings, layout.rings.dropFirst()) {
            assertTrue(outer.innerBoundRadius >= inner.outerBoundRadius, "\(label): rings \(inner.ringIndex)/\(outer.ringIndex) overlap")
        }
        assertTrue((layout.rings.last?.outerBoundRadius ?? 0) <= layout.outerDiscRadius, "\(label): icons stay inside the disc")
    }

    runner.suite("Folder Size: Match Main Ring vs Fit Contents") {
        let smallFolder = OrbitalPage(name: "Small", rings: [OrbitalRing(name: "Inner", items: apps(3, "Small"))])
        let root = OrbitalPage(name: "Root", rings: [
            OrbitalRing(name: "Inner", items: apps(8, "Inner") + [.folder(page: smallFolder)]),
            OrbitalRing(name: "Outer", items: apps(14, "Outer"))
        ])

        runner.test("defaults to Fit Contents, decodes old configs, ignores unknown values, and round-trips") {
            assertEqual(AppearanceConfiguration.default.folderSizing, .fitContents, "Existing setups keep today's behaviour")
            let legacy = try JSONDecoder().decode(AppearanceConfiguration.self, from: Data(#"{"iconSize": 50}"#.utf8))
            assertEqual(legacy.folderSizing, .fitContents)
            let future = try JSONDecoder().decode(AppearanceConfiguration.self, from: Data(#"{"folderSizing": "giant"}"#.utf8))
            assertEqual(future.folderSizing, .fitContents, "Unknown values fall back instead of failing the config")
            let matched = appearance(.matchMainRing)
            assertEqual(try JSONDecoder().decode(AppearanceConfiguration.self, from: JSONEncoder().encode(matched)), matched)
            var preset = matched
            LayoutPreset.allCases.first?.apply(to: &preset)
            assertEqual(preset.folderSizing, .matchMainRing, "Layout presets keep the folder size choice")
        }

        runner.test("a small folder opens at the main ring's size with its icons on the main ring's inner track") {
            let a = appearance(.matchMainRing)
            let main = engine.layout(page: root, appearance: a, availableBounds: screen)
            let folder = engine.layout(page: smallFolder, inRoot: root, appearance: a, availableBounds: screen)
            assertEqual(folder.outerDiscRadius, main.outerDiscRadius)
            assertEqual(folder.panelSize, main.panelSize)
            assertEqual(folder.center, main.center)
            assertApproxEqual(folder.rings[0].radius, main.rings[0].radius, accuracy: 0.001)
            assertEqual(folder.fitStatus, .fits)
            assertEqual(folder.rings[0].effectiveIconSize, main.rings[0].effectiveIconSize, "Icons keep their normal size")
            assertNoOverlap(folder, "small folder")

            // Same folder with Fit Contents is smaller (today's behaviour is unchanged).
            let fitted = engine.layout(page: smallFolder, inRoot: root, appearance: appearance(.fitContents), availableBounds: screen)
            assertTrue(fitted.outerDiscRadius < main.outerDiscRadius)
            assertEqual(fitted, engine.layout(page: smallFolder, appearance: appearance(.fitContents), availableBounds: screen))
        }

        runner.test("a folder with more apps than the main ring holds still grows, exactly as with Fit Contents") {
            let crowded = OrbitalPage(name: "Crowded", rings: [OrbitalRing(name: "Inner", items: apps(30, "Crowded"))])
            let smallRoot = OrbitalPage(name: "Root", rings: [OrbitalRing(name: "Inner", items: apps(4, "Root") + [.folder(page: crowded)])])
            let main = engine.layout(page: smallRoot, appearance: appearance(.matchMainRing), availableBounds: screen)
            let matched = engine.layout(page: crowded, inRoot: smallRoot, appearance: appearance(.matchMainRing), availableBounds: screen)
            let fitted = engine.layout(page: crowded, inRoot: smallRoot, appearance: appearance(.fitContents), availableBounds: screen)
            assertTrue(matched.outerDiscRadius > main.outerDiscRadius, "Crowded folder is larger than the main ring")
            assertEqual(matched.outerDiscRadius, fitted.outerDiscRadius)
            assertApproxEqual(matched.rings[0].radius, fitted.rings[0].radius, accuracy: 0.001)
            assertNoOverlap(matched, "crowded folder")
        }

        runner.test("a folder with more rings than the main ring keeps ring 1 on the main track and stacks the rest outside") {
            let twoRing = OrbitalPage(name: "Two", rings: [
                OrbitalRing(name: "A", items: apps(3, "A")),
                OrbitalRing(name: "B", items: apps(5, "B"))
            ])
            let oneRingRoot = OrbitalPage(name: "Root", rings: [OrbitalRing(name: "Inner", items: apps(10, "Root") + [.folder(page: twoRing)])])
            let a = appearance(.matchMainRing)
            let main = engine.layout(page: oneRingRoot, appearance: a, availableBounds: screen)
            let folder = engine.layout(page: twoRing, inRoot: oneRingRoot, appearance: a, availableBounds: screen)
            assertApproxEqual(folder.rings[0].radius, main.rings[0].radius, accuracy: 0.001)
            assertTrue(folder.outerDiscRadius >= main.outerDiscRadius)
            assertNoOverlap(folder, "two-ring folder")
        }

        runner.test("an empty folder opens at the main ring's size; the main ring itself is never affected") {
            let empty = OrbitalPage(name: "Empty", rings: [])
            let a = appearance(.matchMainRing)
            let main = engine.layout(page: root, appearance: a, availableBounds: screen)
            assertEqual(engine.layout(page: empty, inRoot: root, appearance: a, availableBounds: screen).outerDiscRadius, main.outerDiscRadius)
            assertEqual(engine.layout(page: root, inRoot: root, appearance: a, availableBounds: screen), main)
            assertEqual(engine.layout(page: root, appearance: appearance(.fitContents), availableBounds: screen).outerDiscRadius, main.outerDiscRadius)
            // A cached main-ring layout gives the same answer as computing it fresh (what the launcher does).
            assertEqual(
                engine.layout(page: smallFolder, inRoot: root, appearance: a, availableBounds: screen, rootLayout: main),
                engine.layout(page: smallFolder, inRoot: root, appearance: a, availableBounds: screen)
            )
        }

        runner.test("on a cramped display the option never makes a folder fit worse than Fit Contents") {
            let cramped = CGRect(x: 0, y: 0, width: 520, height: 520)
            let maxUsable = min(cramped.width, cramped.height) - RingLayoutEngine.screenEdgeMargin * 2
            let bigRoot = OrbitalPage(name: "Root", rings: [OrbitalRing(name: "Inner", items: apps(16, "Big"))])
            let folder = OrbitalPage(name: "Folder", rings: [
                OrbitalRing(name: "A", items: apps(6, "FA")),
                OrbitalRing(name: "B", items: apps(10, "FB"))
            ])
            let matched = engine.layout(page: folder, inRoot: bigRoot, appearance: appearance(.matchMainRing), availableBounds: cramped)
            let fitted = engine.layout(page: folder, inRoot: bigRoot, appearance: appearance(.fitContents), availableBounds: cramped)
            assertTrue(matched.outerDiscRadius * 2 <= maxUsable + 0.5, "Matched folder still fits the display")
            assertEqual(matched.fitStatus.isWarning, fitted.fitStatus.isWarning)
            assertNoOverlap(matched, "cramped folder")
        }

        runner.test("with side widgets on, a matched folder keeps the panel exactly where it was") {
            var widgets = WidgetConfiguration.default
            widgets.enabled = true
            let a = appearance(.matchMainRing)
            let main = engine.layout(page: root, appearance: a, availableBounds: screen)
            let folder = engine.layout(page: smallFolder, inRoot: root, appearance: a, availableBounds: screen)
            guard let rootWing = WidgetWingLayout.compute(ringLayout: main, widgets: widgets, side: .right),
                  let folderWing = WidgetWingLayout.compute(ringLayout: folder, widgets: widgets, side: .right) else {
                TestRunner.shared.recordFailure("Expected wing layouts")
                return
            }
            assertEqual(folderWing.composedSize, rootWing.composedSize)
            assertEqual(folderWing.discCenter, rootWing.discCenter)
            assertEqual(folderWing.wingFrame, rootWing.wingFrame)
        }
    }
}
