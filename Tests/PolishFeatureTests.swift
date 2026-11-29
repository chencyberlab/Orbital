import AppKit
import Carbon
import Foundation

@MainActor
func runPolishFeatureTests() async {
    let runner = TestRunner.shared

    let baseTmp = ProcessInfo.processInfo.environment["ORBITAL_TEST_TMPDIR"]
        ?? FileManager.default.temporaryDirectory.path

    func makeTempDir(_ label: String) -> URL {
        let dir = URL(fileURLWithPath: baseTmp, isDirectory: true)
            .appendingPathComponent("polish-\(label)-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    func makeModel(_ label: String) -> (model: OrbitalAppModel, store: ConfigurationStore, hotkeys: HotkeyManager) {
        let store = ConfigurationStore(configDirectory: makeTempDir(label))
        let appService = ApplicationService()
        let hotkeys = HotkeyManager()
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
        return (model, store, hotkeys)
    }

    func app(_ name: String) -> OrbitalItem {
        // No bundle identifier: resolves as "missing" instantly; only the display name matters here.
        .application(name: name, bundleIdentifier: nil, path: "/Applications/OrbitalTest-\(name).app")
    }

    func key(_ characters: String, _ keyCode: Int, _ modifiers: NSEvent.ModifierFlags = []) -> NSEvent {
        NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0, windowNumber: 0,
            context: nil, characters: characters, charactersIgnoringModifiers: characters,
            isARepeat: false, keyCode: UInt16(keyCode)
        )!
    }

    func makeLauncher(
        page: OrbitalPage,
        appearance: AppearanceConfiguration = .default,
        isAtRoot: Bool = true,
        breadcrumb: String? = nil
    ) -> (LauncherWindowController, LauncherRadialView, PageLayoutResult) {
        let store = ConfigurationStore(configDirectory: makeTempDir("launcher"))
        let appService = ApplicationService()
        let cache = IconCache(applicationService: appService, configStore: store)
        let layout = RingLayoutEngine().layout(page: page, appearance: appearance, availableBounds: CGRect(x: 0, y: 0, width: 1728, height: 1080))
        let wc = LauncherWindowController()
        let rv = wc.radialView
        rv.frame = CGRect(origin: .zero, size: layout.panelSize)
        rv.render(layout: layout, page: page, appearance: appearance, showTooltips: true, isAtRoot: isAtRoot,
                  iconCache: cache, applicationService: appService, breadcrumbTitle: breadcrumb)
        return (wc, rv, layout)
    }

    let names = ["Safari", "System Settings", "Slack", "Notes", "Visual Studio Code", "Calculator"]
    let page = OrbitalPage(name: "Root", rings: [OrbitalRing(name: "Inner", items: names.map(app))])

    await runner.suiteAsync("Launcher Polish: Keyboard, Search, Style & Settings Undo") {
        runner.test("search ranking prefers prefixes, then word starts, initials, and substrings") {
            assertEqual(LauncherSearch.matchScore(query: "saf", name: "Safari"), 0)
            assertEqual(LauncherSearch.matchScore(query: "set", name: "System Settings"), 1)
            assertEqual(LauncherSearch.matchScore(query: "vsc", name: "Visual Studio Code"), 2)
            assertEqual(LauncherSearch.matchScore(query: "note", name: "OneNote"), 1, "Camel-case words count as words")
            assertEqual(LauncherSearch.matchScore(query: "ari", name: "Safari"), 3)
            assertEqual(LauncherSearch.matchScore(query: "café", name: "Cafe Menu"), 0, "Diacritic-insensitive")
            assertEqual(LauncherSearch.matchScore(query: "xyz", name: "Safari"), nil)
            assertEqual(LauncherSearch.bestMatchIndex(query: "s", names: names), 2, "Ties go to the shorter name (Slack)")
            assertEqual(LauncherSearch.bestMatchIndex(query: "sa", names: names), 0)
        }

        runner.test("type-to-search dims non-matches, selects the best match, and Return opens it") {
            let (wc, rv, layout) = makeLauncher(page: page)
            defer { wc.teardown() }
            var activated: [String] = []
            rv.onItemActivated = { activated.append($0.displayName) }
            let ids = layout.rings[0].items.map(\.itemID)

            assertTrue(rv.handleKeyDown(key("s", kVK_ANSI_S)))
            assertTrue(rv.handleKeyDown(key("a", kVK_ANSI_A)))
            assertEqual(rv.searchQuery, "sa")
            assertEqual(rv.hoveredItemIDForTesting, ids[0], "Safari is the best match for “sa”")
            assertTrue(rv.targetIsKeyboardFocusedForTesting, "Keyboard selection shows a focus ring")
            assertEqual(rv.dimmedItemIDsForTesting, Set(ids.dropFirst()), "Everything except Safari is dimmed")
            assertEqual(rv.titlePillTextForTesting, "sa", "The query is shown on the disc")

            // Delete edits the search; Escape clears it before it would close the launcher.
            assertTrue(rv.handleKeyDown(key("\u{7F}", kVK_Delete)))
            assertEqual(rv.searchQuery, "s")
            assertTrue(rv.handleKeyDown(key("\u{1B}", kVK_Escape)))
            assertEqual(rv.searchQuery, "")
            assertTrue(rv.dimmedItemIDsForTesting.isEmpty)
            assertEqual(rv.titlePillTextForTesting, nil, "No pill at Root without a search")
            assertFalse(rv.handleKeyDown(key("\u{1B}", kVK_Escape)), "Second Escape is left to the panel (close)")
            assertFalse(rv.handleKeyDown(key("\u{7F}", kVK_Delete)), "Delete with no search is left to the panel (back)")
            assertFalse(rv.handleKeyDown(key("w", kVK_ANSI_W, .command)), "⌘ shortcuts are not swallowed")

            for character in "vsc" {
                _ = rv.handleKeyDown(key(String(character), 0))
            }
            assertTrue(rv.handleKeyDown(key("\r", kVK_Return)))
            assertEqual(activated, ["Visual Studio Code"], "Initials match + Return opens the app")

            for character in "zzz" {
                _ = rv.handleKeyDown(key(String(character), 0))
            }
            assertEqual(rv.hoveredItemIDForTesting, nil)
            assertTrue(rv.titlePillTextForTesting?.contains("No match") == true)
        }

        runner.test("arrow keys move spatially and Tab cycles in ring order") {
            let (wc, rv, layout) = makeLauncher(page: page)
            defer { wc.teardown() }
            let ids = layout.rings[0].items.map(\.itemID) // six items: 0 at 12 o'clock, then clockwise

            assertTrue(rv.handleKeyDown(key("", kVK_UpArrow)))
            assertEqual(rv.hoveredItemIDForTesting, ids[0], "Up from the centre selects the top item")
            _ = rv.handleKeyDown(key("", kVK_UpArrow))
            assertEqual(rv.hoveredItemIDForTesting, ids[0], "Nothing lies above the top item, so Up keeps it selected")
            _ = rv.handleKeyDown(key("", kVK_DownArrow))
            assertEqual(rv.hoveredItemIDForTesting, ids[3], "Down from the top crosses to the bottom item")
            _ = rv.handleKeyDown(key("", kVK_LeftArrow))
            assertEqual(rv.hoveredItemIDForTesting, ids[4], "Left from the bottom goes to the lower-left item")
            _ = rv.handleKeyDown(key("\t", kVK_Tab))
            assertEqual(rv.hoveredItemIDForTesting, ids[5])
            _ = rv.handleKeyDown(key("\t", kVK_Tab))
            assertEqual(rv.hoveredItemIDForTesting, ids[0], "Tab wraps around")
            _ = rv.handleKeyDown(key("\t", kVK_Tab, .shift))
            assertEqual(rv.hoveredItemIDForTesting, ids[5], "Shift-Tab goes backwards")
        }

        runner.test("folder path pill shows inside folders and stays hidden at Root") {
            let (wcFolder, folderView, _) = makeLauncher(page: page, isAtRoot: false, breadcrumb: "Work › Design")
            assertEqual(folderView.titlePillTextForTesting, "Work › Design")
            wcFolder.teardown()
            let (wcRoot, rootView, _) = makeLauncher(page: page, isAtRoot: true)
            assertEqual(rootView.titlePillTextForTesting, nil)
            wcRoot.teardown()
        }

        runner.test("Bloom opening animates every icon outward; Zoom animates only the disc") {
            var bloom = AppearanceConfiguration.default
            bloom.entranceStyle = .bloom
            let (wcBloom, bloomView, _) = makeLauncher(page: page, appearance: bloom)
            bloomView.prepareForEntrance(motion: .full)
            bloomView.animateOpen(motion: .full) {}
            let bloomed = bloomView.activePageContainerForTesting.subviews.filter {
                $0.layer?.animation(forKey: "orbital.open.radiate") != nil
            }
            assertEqual(bloomed.count, names.count, "Every icon blooms")
            wcBloom.teardown()

            var zoom = AppearanceConfiguration.default
            zoom.entranceStyle = .zoom
            let (wcZoom, zoomView, _) = makeLauncher(page: page, appearance: zoom)
            zoomView.prepareForEntrance(motion: .full)
            zoomView.animateOpen(motion: .full) {}
            let zoomed = zoomView.activePageContainerForTesting.subviews.filter {
                $0.layer?.animation(forKey: "orbital.open.radiate") != nil
            }
            assertTrue(zoomed.isEmpty)
            wcZoom.teardown()
        }

        runner.test("context menus offer the right actions for apps, folders, and missing apps") {
            let store = ConfigurationStore(configDirectory: makeTempDir("menu"))
            let appService = ApplicationService()
            let folder = OrbitalPage(name: "Tools", rings: [OrbitalRing(name: "Inner")])
            let calculator = OrbitalItem.application(name: "Calculator", bundleIdentifier: "com.apple.calculator", path: "/System/Applications/Calculator.app")
            let ghost = OrbitalItem.application(name: "Ghost", bundleIdentifier: nil, path: "/Applications/Ghost999.app")
            var config = OrbitalConfiguration()
            config.root.rings[0].items = [calculator, .folder(page: folder), ghost]
            let controller = LauncherController(
                configuration: config,
                layoutEngine: RingLayoutEngine(),
                iconCache: IconCache(applicationService: appService, configStore: store),
                applicationService: appService
            )
            defer { controller.teardown() }
            let titles: (OrbitalItem) -> [String] = { item in
                (controller.makeContextMenu(for: item)?.items ?? []).filter { !$0.isSeparatorItem }.map(\.title)
            }

            let appTitles = titles(calculator)
            assertTrue(appTitles.contains("Show in Finder"), "\(appTitles)")
            assertTrue(appTitles.contains("Open") || appTitles.contains("Switch To"), "\(appTitles)")
            assertTrue(appTitles.contains("Edit in Settings…"), "\(appTitles)")
            assertEqual(titles(.folder(page: folder)), ["Open Folder", "Edit “Tools” in Settings…"])
            assertEqual(titles(ghost), ["Repair “Ghost” in Settings…"])
        }

        runner.test("new style options decode with defaults, and unknown values never fail the configuration") {
            let legacy = try JSONDecoder().decode(AppearanceConfiguration.self, from: Data(#"{"iconSize": 52}"#.utf8))
            assertEqual(legacy.iconSize, 52)
            assertEqual(legacy.accent, .system)
            assertEqual(legacy.backdropStyle, .glass)
            assertEqual(legacy.entranceStyle, .bloom)
            assertTrue(legacy.showRingGuides && legacy.showRunningIndicators)

            let future = try JSONDecoder().decode(
                AppearanceConfiguration.self,
                from: Data(#"{"accent": "teal", "backdropStyle": "neon", "theme": "sepia"}"#.utf8)
            )
            assertEqual(future.accent, .system)
            assertEqual(future.backdropStyle, .glass)
            assertEqual(future.theme, .adaptive)

            let behavior = try JSONDecoder().decode(BehaviorConfiguration.self, from: Data(#"{"showTooltips": false}"#.utf8))
            assertFalse(behavior.showTooltips)
            assertTrue(behavior.magneticSelection, "New behaviour option defaults on for existing configs")

            var styled = AppearanceConfiguration.default
            styled.accent = .purple
            styled.backdropStyle = .tinted
            styled.entranceStyle = .zoom
            styled.showRingGuides = false
            let roundTrip = try JSONDecoder().decode(AppearanceConfiguration.self, from: JSONEncoder().encode(styled))
            assertEqual(roundTrip, styled)
        }

        runner.test("layout presets apply and are recognised") {
            assertTrue(LayoutPreset.balanced.matches(.default))
            var appearance = AppearanceConfiguration.default
            LayoutPreset.compact.apply(to: &appearance)
            assertTrue(LayoutPreset.compact.matches(appearance))
            assertFalse(LayoutPreset.balanced.matches(appearance))
            try ConfigurationValidator.validate(OrbitalConfiguration(appearance: appearance))
            LayoutPreset.spacious.apply(to: &appearance)
            try ConfigurationValidator.validate(OrbitalConfiguration(appearance: appearance))
        }

        runner.test("Settings edits support undo and redo, including coalesced slider bursts and Reset") {
            let (model, store, hotkeys) = makeModel("undo")
            defer { hotkeys.unregisterAll() }
            let rootID = model.configuration.root.id
            let ringID = model.configuration.root.rings[0].id
            let firstItem = model.configuration.root.rings[0].items[0]

            model.deleteItem(itemID: firstItem.id)
            assertEqual(model.undoManager.undoActionName, "Remove from Orbital")
            model.undoManager.undo()
            assertEqual(model.configuration.root.rings[0].items.first?.id, firstItem.id, "Undo restores the item")
            assertEqual(store.load().configuration.root.rings[0].items.first?.id, firstItem.id, "…and saves it")
            model.undoManager.redo()
            assertFalse(model.configuration.root.rings[0].items.contains { $0.id == firstItem.id }, "Redo removes it again")

            // A whole slider drag is one undo step.
            let originalSize = model.configuration.appearance.iconSize
            for size in stride(from: 60.0, through: 72.0, by: 1.0) {
                model.mutateConfiguration(actionName: "Change Appearance", coalescing: true) { $0.appearance.iconSize = size }
            }
            model.undoManager.undo()
            assertEqual(model.configuration.appearance.iconSize, originalSize)
            assertFalse(model.hasPendingChanges)
            assertEqual(store.load().configuration.appearance.iconSize, originalSize)

            // Adding several apps is a single step.
            let apps = [
                DiscoveredApplication(name: "One", bundleIdentifier: nil, path: "/Applications/OrbitalOne.app"),
                DiscoveredApplication(name: "Two", bundleIdentifier: nil, path: "/Applications/OrbitalTwo.app")
            ]
            let countBefore = model.configuration.root.rings[0].items.count
            model.addApplications(apps, toRing: ringID, onPage: rootID)
            assertEqual(model.configuration.root.rings[0].items.count, countBefore + 2)
            assertTrue(model.applicationPaths(onPage: rootID).isSuperset(of: ["/Applications/OrbitalOne.app", "/Applications/OrbitalTwo.app"]))
            model.undoManager.undo()
            assertEqual(model.configuration.root.rings[0].items.count, countBefore)

            // Reset is undoable too.
            model.mutateConfiguration { $0.appearance.accent = .pink }
            model.resetToStarterConfiguration()
            assertEqual(model.configuration.appearance.accent, .system)
            assertEqual(model.undoManager.undoActionName, "Reset Configuration")
            model.undoManager.undo()
            assertEqual(model.configuration.appearance.accent, .pink, "Undo Reset brings the previous setup back")
        }

        await runner.testAsync("installed-app discovery is cached between picker opens") {
            let (model, _, hotkeys) = makeModel("discovery")
            defer { hotkeys.unregisterAll() }
            let first = await model.discoveredApplications()
            let start = ProcessInfo.processInfo.systemUptime
            let second = await model.discoveredApplications()
            let elapsedMs = (ProcessInfo.processInfo.systemUptime - start) * 1000
            assertEqual(first, second)
            assertTrue(elapsedMs < 5, "Cached discovery should be instant, took \(elapsedMs) ms")
        }

        runner.test("drag reorder preview: rows take the hovered slot, cross rings, and ignore their own ring's background") {
            let a = (0..<5).map { app("A\($0)") }
            let b = (0..<2).map { app("B\($0)") }
            let ringA = OrbitalRing(name: "A", items: a)
            let ringB = OrbitalRing(name: "B", items: b)
            let ringC = OrbitalRing(name: "C", items: [])
            let rings = [ringA, ringB, ringC]
            let names: ([OrbitalRing]?) -> [[String]] = { $0?.map { $0.items.map(\.displayName) } ?? [] }

            assertEqual(names(RingDragReorder.moving(a[0].id, in: rings, toRing: ringA.id, over: a[2].id)),
                        [["A1", "A2", "A0", "A3", "A4"], ["B0", "B1"], []], "Dragging down takes the hovered slot")
            assertEqual(names(RingDragReorder.moving(a[4].id, in: rings, toRing: ringA.id, over: a[1].id)),
                        [["A0", "A4", "A1", "A2", "A3"], ["B0", "B1"], []], "Dragging up takes the hovered slot")
            assertEqual(names(RingDragReorder.moving(a[1].id, in: rings, toRing: ringB.id, over: b[1].id)),
                        [["A0", "A2", "A3", "A4"], ["B0", "A1", "B1"], []], "Crossing rings inserts at the hovered row")
            assertEqual(names(RingDragReorder.moving(a[1].id, in: rings, toRing: ringC.id, over: nil)),
                        [["A0", "A2", "A3", "A4"], ["B0", "B1"], ["A1"]], "Another ring's background appends")
            assertTrue(RingDragReorder.moving(a[1].id, in: rings, toRing: ringA.id, over: nil) == nil,
                       "Gaps in its own ring never jump the item to the end")
            assertTrue(RingDragReorder.moving(a[1].id, in: rings, toRing: ringA.id, over: a[1].id) == nil,
                       "Hovering its own row is a no-op")
        }

        runner.test("dropping saves exactly the order that was previewed, for every drag target") {
            let a = (0..<4).map { app("A\($0)") }
            let b = (0..<3).map { app("B\($0)") }
            let original = OrbitalPage(name: "Root", rings: [
                OrbitalRing(name: "A", items: a),
                OrbitalRing(name: "B", items: b),
                OrbitalRing(name: "C", items: [])
            ])
            let allItems = a + b
            var checked = 0
            for dragged in allItems {
                for ring in original.rings {
                    for target in [nil] + ring.items.map(\.id) as [UUID?] {
                        // Preview one hop, then a second hop from there (like dragging across several rows).
                        guard let first = RingDragReorder.moving(dragged.id, in: original.rings, toRing: ring.id, over: target) else { continue }
                        var previews = [first]
                        for secondRing in first {
                            for secondTarget in [nil] + secondRing.items.map(\.id) as [UUID?] {
                                if let second = RingDragReorder.moving(dragged.id, in: first, toRing: secondRing.id, over: secondTarget) {
                                    previews.append(second)
                                }
                            }
                        }
                        for preview in previews {
                            guard let position = RingDragReorder.locate(dragged.id, in: preview) else {
                                TestRunner.shared.recordFailure("Dragged item vanished from preview")
                                continue
                            }
                            var saved = original
                            try FolderNavigator.moveItem(
                                itemID: dragged.id,
                                toPage: original.id,
                                ringID: preview[position.ringIndex].id,
                                at: position.itemIndex,
                                in: &saved
                            )
                            if saved.rings != preview {
                                TestRunner.shared.recordFailure("Saved order differs from preview when dragging \(dragged.displayName)")
                            }
                            checked += 1
                        }
                    }
                }
            }
            assertTrue(checked > 100, "Expected to check many drag paths, checked \(checked)")
        }

        runner.test("only one Orbital can hold a configuration folder; the lock frees when its holder goes away") {
            let dir = makeTempDir("single-instance")
            var first = SingleInstanceLock.acquire(configDirectory: dir)
            assertTrue(first != nil, "First instance gets the lock")
            assertTrue(SingleInstanceLock.acquire(configDirectory: dir) == nil, "A second instance is refused")
            let owner = try String(contentsOf: dir.appendingPathComponent(SingleInstanceLock.lockFilename), encoding: .utf8)
            assertEqual(owner.trimmingCharacters(in: .whitespacesAndNewlines), "\(ProcessInfo.processInfo.processIdentifier)")

            first = nil
            let again = SingleInstanceLock.acquire(configDirectory: dir)
            assertTrue(again != nil, "Lock is reusable once the first instance exits")
            _ = again

            let otherDir = makeTempDir("single-instance-other")
            assertTrue(SingleInstanceLock.acquire(configDirectory: otherDir) != nil, "Separate config folders don't block each other")
        }

        await runner.testAsync("a lock held by another process blocks startup until that process exits") {
            let dir = makeTempDir("single-instance-process")
            let lockPath = dir.appendingPathComponent(SingleInstanceLock.lockFilename).path
            let holder = Process()
            holder.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
            holder.arguments = ["-c", """
            import fcntl, sys, time
            f = open(sys.argv[1], "a+")
            fcntl.flock(f, fcntl.LOCK_EX)
            print("locked", flush=True)
            time.sleep(1.2)
            """, lockPath]
            let output = Pipe()
            holder.standardOutput = output
            try holder.run()
            _ = output.fileHandleForReading.availableData // wait for "locked"

            assertTrue(SingleInstanceLock.acquire(configDirectory: dir) == nil, "Refused while another process holds the lock")
            while holder.isRunning {
                try await Task.sleep(for: .milliseconds(100))
            }
            assertTrue(SingleInstanceLock.acquire(configDirectory: dir) != nil, "Available once that process has exited")
        }

        await runner.testAsync("a duplicate launch asks the running instance (same config folder only) to open") {
            let dir = makeTempDir("single-instance-notify")
            var received = 0
            let observer = DistributedNotificationCenter.default().addObserver(
                forName: SingleInstanceLock.activateRunningInstanceNotification,
                object: dir.standardizedFileURL.path,
                queue: .main
            ) { _ in
                MainActor.assumeIsolated { received += 1 }
            }
            defer { DistributedNotificationCenter.default().removeObserver(observer) }

            SingleInstanceLock.notifyRunningInstance(configDirectory: makeTempDir("unrelated"))
            SingleInstanceLock.notifyRunningInstance(configDirectory: dir)
            for _ in 0..<20 where received == 0 {
                try await Task.sleep(for: .milliseconds(50))
            }
            try await Task.sleep(for: .milliseconds(150))
            assertEqual(received, 1, "Only the instance for this config folder reacts")
        }

        runner.test("move menu lists every folder by its path so nesting is clear") {
            let deep = OrbitalPage(name: "Design", rings: [OrbitalRing(name: "Inner")], symbolName: "paintbrush.fill")
            let work = OrbitalPage(name: "Work", rings: [OrbitalRing(name: "Inner", items: [.folder(page: deep)])])
            let root = OrbitalPage(name: "Root", rings: [OrbitalRing(name: "Inner", items: [.folder(page: work), app("Mail")])])
            let destinations = RingsFoldersEditorView.folderDestinations(in: root)
            assertEqual(destinations.map(\.path), ["Root", "Work", "Work › Design"])
            assertEqual(destinations.map(\.symbolName), ["circle.circle", "folder", "paintbrush.fill"])
        }

        runner.test("shortcut labels follow the keyboard layout with US fallbacks") {
            assertEqual(HotkeyConfiguration.specialKeyName(for: UInt32(kVK_Space)), "Space")
            assertEqual(HotkeyConfiguration.ansiKeyName(for: UInt32(kVK_ANSI_A)), "A")
            if let localized = HotkeyConfiguration.layoutCharacter(for: UInt32(kVK_ANSI_A)) {
                assertEqual(localized, localized.uppercased())
                assertEqual(localized.count, 1)
            } else {
                TestRunner.shared.recordFailure("Current keyboard layout should translate the A key")
            }
            assertEqual(HotkeyConfiguration.layoutCharacter(for: UInt32(kVK_Return)) == nil
                || HotkeyConfiguration.specialKeyName(for: UInt32(kVK_Return)) != nil, true)
        }
    }
}
