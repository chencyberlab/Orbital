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
            runFolderSizingTests()
            runFolderNavigatorTests()
            runConfigurationStoreTests()
            runLauncherStateMachineTests()
            runKeepOpenAfterLaunchTests()
            await runServicesIntegrationTests()
            runLauncherInteractionTests()
            await runSettingsModelTests()
            await runPolishFeatureTests()
            await runWidgetFeatureTests()
            await runWidgetHardeningTests()
            await runShortcutFeatureTests()
            await runShortcutHardeningTests()
            await runVersioningBackupNetworkTests()
            TestRunner.shared.finishAndExit()
        }

        RunLoop.main.run()
    }
}
