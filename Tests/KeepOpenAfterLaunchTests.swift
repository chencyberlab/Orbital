import AppKit
import Foundation

@MainActor
func runKeepOpenAfterLaunchTests() {
    let runner = TestRunner.shared

    let baseTmp = ProcessInfo.processInfo.environment["ORBITAL_TEST_TMPDIR"]
        ?? FileManager.default.temporaryDirectory.path

    func makeTempDir(_ label: String) -> URL {
        let dir = URL(fileURLWithPath: baseTmp, isDirectory: true)
            .appendingPathComponent("keep-open-\(label)-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    runner.suite("Keep Orbital open after opening an item") {
        runner.test("the option is off by default and existing configurations keep closing after a launch") {
            assertFalse(BehaviorConfiguration.default.keepOpenAfterLaunch)
            assertFalse(OrbitalConfiguration().behavior.keepOpenAfterLaunch)

            let legacy = try JSONDecoder().decode(BehaviorConfiguration.self, from: Data(#"{"showTooltips": false}"#.utf8))
            assertFalse(legacy.keepOpenAfterLaunch, "Configs written before the option existed keep auto-close")

            let garbage = try JSONDecoder().decode(BehaviorConfiguration.self, from: Data(#"{"keepOpenAfterLaunch": "yes"}"#.utf8))
            assertFalse(garbage.keepOpenAfterLaunch, "An unreadable value falls back to the default instead of failing")
        }

        runner.test("the option round-trips and does not raise the schema needed to read the configuration") {
            var config = OrbitalConfiguration()
            config.behavior.keepOpenAfterLaunch = true
            let decoded = try JSONDecoder().decode(OrbitalConfiguration.self, from: JSONEncoder().encode(config))
            assertTrue(decoded.behavior.keepOpenAfterLaunch)
            assertEqual(config.minimumReaderSchemaVersion, 1, "Older Orbital versions ignore the unknown key")
            try ConfigurationValidator.validate(config)
        }

        runner.test("the setting is saved through the configuration store") {
            let store = ConfigurationStore(configDirectory: makeTempDir("keep-open"))
            var config = OrbitalConfiguration()
            config.behavior.keepOpenAfterLaunch = true
            try store.save(config)
            assertTrue(store.load().configuration.behavior.keepOpenAfterLaunch)
        }

        runner.test("handoff targets normalise empty identifiers to unknown") {
            assertTrue(LaunchHandoffTarget(bundleIdentifier: "", bundlePath: "").isUnknown)
            assertTrue(LaunchHandoffTarget.unknown.isUnknown)
            assertFalse(LaunchHandoffTarget(bundleIdentifier: "com.apple.Notes", bundlePath: nil).isUnknown)
        }

        runner.test("the opened app is accepted by bundle identifier or path for as long as the launcher stays open") {
            let start = Date(timeIntervalSinceReferenceDate: 1_000)
            var handoff = LaunchHandoff()
            handoff.add(LaunchHandoffTarget(bundleIdentifier: "com.apple.Notes", bundlePath: "/System/Applications/Notes.app"), now: start)
            let later = start.addingTimeInterval(LaunchHandoff.gracePeriod + 60)

            assertTrue(handoff.accepts(bundleIdentifier: "com.apple.Notes", bundlePath: nil, now: later))
            assertTrue(handoff.accepts(bundleIdentifier: nil, bundlePath: "/System/Applications/Notes.app", now: later))
            assertFalse(handoff.accepts(bundleIdentifier: "com.apple.Safari", bundlePath: "/Applications/Safari.app", now: later),
                        "Switching to an unrelated app after the grace period closes the launcher")
            assertFalse(handoff.accepts(bundleIdentifier: nil, bundlePath: nil, now: later))
        }

        runner.test("any app activating right after a launch is accepted (handler may differ from Launch Services' answer)") {
            let start = Date(timeIntervalSinceReferenceDate: 2_000)
            var handoff = LaunchHandoff()
            handoff.add(LaunchHandoffTarget(bundleIdentifier: "com.apple.Safari", bundlePath: nil), now: start)
            assertTrue(handoff.accepts(bundleIdentifier: "com.google.Chrome", bundlePath: nil, now: start.addingTimeInterval(1)))
            assertFalse(handoff.accepts(bundleIdentifier: "com.google.Chrome", bundlePath: nil,
                                        now: start.addingTimeInterval(LaunchHandoff.gracePeriod + 0.5)))
        }

        runner.test("an unknown handler gets a longer grace period, and each launch extends it") {
            let start = Date(timeIntervalSinceReferenceDate: 3_000)
            var handoff = LaunchHandoff()
            handoff.add(.unknown, now: start)
            assertTrue(handoff.targets.isEmpty)
            let afterShortGrace = start.addingTimeInterval(LaunchHandoff.gracePeriod + 1)
            assertTrue(handoff.accepts(bundleIdentifier: "com.example.Slow", bundlePath: nil, now: afterShortGrace))
            assertFalse(handoff.accepts(bundleIdentifier: "com.example.Slow", bundlePath: nil,
                                        now: start.addingTimeInterval(LaunchHandoff.unknownTargetGracePeriod + 1)))

            // A later known launch never shortens an earlier, longer grace period.
            handoff.add(LaunchHandoffTarget(bundleIdentifier: "com.apple.Notes", bundlePath: nil), now: start.addingTimeInterval(1))
            assertTrue(handoff.accepts(bundleIdentifier: "com.example.Slow", bundlePath: nil, now: afterShortGrace))

            // Adding the same target twice keeps one entry.
            handoff.add(LaunchHandoffTarget(bundleIdentifier: "com.apple.Notes", bundlePath: nil), now: start.addingTimeInterval(2))
            assertEqual(handoff.targets.count, 1)
        }

        runner.test("application items hand off to their own bundle") {
            let calculator = ApplicationReference(name: "Calculator", bundleIdentifier: "com.apple.calculator",
                                                  path: "/System/Applications/Calculator.app")
            let target = LauncherController.launchHandoffTarget(
                for: calculator,
                resolvedURL: URL(fileURLWithPath: "/System/Applications/Calculator.app")
            )
            assertEqual(target.bundleIdentifier, "com.apple.calculator")
            assertEqual(target.bundlePath, "/System/Applications/Calculator.app")

            // Without a stored identifier, the identifier is read from the resolved bundle.
            let unnamed = ApplicationReference(name: "Calculator", bundleIdentifier: nil, path: "/System/Applications/Calculator.app")
            let fromBundle = LauncherController.launchHandoffTarget(
                for: unnamed,
                resolvedURL: URL(fileURLWithPath: "/System/Applications/Calculator.app")
            )
            assertEqual(fromBundle.bundleIdentifier, "com.apple.calculator")
        }

        runner.test("a launch handoff is cleared when the launcher is shown or hidden") {
            let wc = LauncherWindowController()
            defer { wc.teardown() }
            assertFalse(wc.isLaunchHandoffActiveForTesting)
            wc.beginLaunchHandoff(to: LaunchHandoffTarget(bundleIdentifier: "com.apple.Notes", bundlePath: nil))
            assertTrue(wc.isLaunchHandoffActiveForTesting)
            wc.finishHidingPanel(reason: .escape)
            assertFalse(wc.isLaunchHandoffActiveForTesting, "A hidden launcher never resists focus changes")

            wc.beginLaunchHandoff(to: .unknown)
            wc.endLaunchHandoff()
            assertFalse(wc.isLaunchHandoffActiveForTesting)
        }
    }
}
