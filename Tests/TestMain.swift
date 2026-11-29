import AppKit
import Foundation

@main
@MainActor
enum OrbitalTestEntry {
    static func main() {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.prohibited)

        Task { @MainActor in
            runRingLayoutEngineTests()
            runFolderNavigatorTests()
            runConfigurationStoreTests()
            runLauncherStateMachineTests()
            await runServicesIntegrationTests()
            runLauncherInteractionTests()
            await runSettingsModelTests()
            await runPolishFeatureTests()
            TestRunner.shared.finishAndExit()
        }

        RunLoop.main.run()
    }
}
