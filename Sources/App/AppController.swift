import AppKit
import Foundation

/// Application delegate and dependency root for Orbital.
/// Maintains accessory/menu-bar-only lifecycle, registers global hotkey, coordinates launcher & settings,
/// and tears down hotkeys/monitors cleanly on quit.
@MainActor
public final class AppController: NSObject, NSApplicationDelegate {
    private var configStore: ConfigurationStore!
    private var applicationService: ApplicationService!
    private var iconCache: IconCache!
    private var layoutEngine: RingLayoutEngine!
    private var hotkeyManager: HotkeyManager!
    private var loginItemService: LoginItemService!
    private var appModel: OrbitalAppModel!
    private var launcherController: LauncherController!
    private var settingsWindowController: SettingsWindowController!
    private var statusBarController: StatusBarController!
    private var signalSources: [DispatchSourceSignal] = []

    public override init() {
        super.init()
    }

    public func applicationDidFinishLaunching(_ notification: Notification) {
        // Ensure Orbital remains a menu bar accessory app with no Dock icon or Cmd-Tab entry.
        NSApp.setActivationPolicy(.accessory)

        configStore = ConfigurationStore()
        let loadReport = configStore.load()

        applicationService = ApplicationService()
        iconCache = IconCache(applicationService: applicationService, configStore: configStore)
        layoutEngine = RingLayoutEngine()
        hotkeyManager = HotkeyManager()
        loginItemService = LoginItemService()

        appModel = OrbitalAppModel(
            loadReport: loadReport,
            configStore: configStore,
            hotkeyManager: hotkeyManager,
            loginItemService: loginItemService,
            applicationService: applicationService,
            iconCache: iconCache,
            layoutEngine: layoutEngine
        )

        launcherController = LauncherController(
            configuration: appModel.configuration,
            layoutEngine: layoutEngine,
            iconCache: iconCache,
            applicationService: applicationService
        )

        settingsWindowController = SettingsWindowController(model: appModel)
        statusBarController = StatusBarController()

        wireCallbacks()
        registerInitialHotkey()
        installTerminationSignalHandlers()
        statusBarController.refreshMenuState()

        if loadReport.recoveredFromCorruption {
            presentCorruptionRecoveryNotice(loadReport)
        }
    }

    public func applicationWillTerminate(_ notification: Notification) {
        teardown()
    }

    public func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        // Menu bar agent stays quietly running after closing Settings.
        false
    }

    public func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        // If the user launches Orbital.app again from Finder while it is already running in the menu bar,
        // open the radial launcher immediately so the app gives clear visual feedback.
        launcherController?.open()
        return true
    }

    // MARK: - Wiring

    private func wireCallbacks() {
        hotkeyManager.onHotKeyPressed = { [weak self] in
            self?.launcherController.toggle()
        }

        appModel.onConfigurationCommitted = { [weak self] updatedConfig in
            self?.launcherController.updateConfiguration(updatedConfig)
            self?.statusBarController.refreshMenuState()
        }

        launcherController.onRequestOpenSettings = { [weak self] in
            self?.settingsWindowController.show(section: .ringsAndFolders)
        }

        statusBarController.currentShortcutProvider = { [weak self] in
            self?.appModel.configuration.hotkey ?? .defaultHotkey
        }
        statusBarController.loginItemStateProvider = { [weak self] in
            self?.appModel.refreshLoginItemState()
            return self?.appModel.loginItemState ?? .disabled
        }
        statusBarController.onOpenOrbital = { [weak self] in
            self?.launcherController.open()
        }
        statusBarController.onManageRingsAndFolders = { [weak self] in
            self?.settingsWindowController.show(section: .ringsAndFolders)
        }
        statusBarController.onOpenSettings = { [weak self] in
            self?.settingsWindowController.show(section: .general)
        }
        statusBarController.onToggleLaunchAtLogin = { [weak self] enabled in
            self?.appModel.setLaunchAtLogin(enabled)
        }
        statusBarController.onAboutOrbital = { [weak self] in
            self?.settingsWindowController.show(section: .about)
        }
        statusBarController.onQuitOrbital = { [weak self] in
            self?.teardown()
            NSApp.terminate(nil)
        }
    }

    private func registerInitialHotkey() {
        let initial = appModel.configuration.hotkey
        let result = hotkeyManager.register(initial)
        if case .failure(let error) = result {
            appModel.lastErrorMessage = error.localizedDescription
        }
    }

    private func presentCorruptionRecoveryNotice(_ report: ConfigurationLoadReport) {
        let backupInfo = report.corruptedBackupPath.map { "\n\nPreserved original file:\n\($0)" } ?? ""
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Orbital Configuration Was Recovered"
        alert.informativeText = "Your previous configuration file could not be read and was backed up safely. Starter defaults have been loaded.\(backupInfo)"
        alert.addButton(withTitle: "Open Backup Settings…")
        alert.addButton(withTitle: "OK")
        if alert.runModal() == .alertFirstButtonReturn {
            settingsWindowController.show(section: .backup)
        }
    }

    private func installTerminationSignalHandlers() {
        for sig in [SIGTERM, SIGINT] {
            signal(sig, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: sig, queue: .main)
            source.setEventHandler { [weak self] in
                self?.teardown()
                NSApp.terminate(nil)
            }
            source.resume()
            signalSources.append(source)
        }
    }

    private func teardown() {
        hotkeyManager?.unregisterAll()
        launcherController?.teardown()
        settingsWindowController?.close()
        statusBarController?.teardown()
        for source in signalSources {
            source.cancel()
        }
        signalSources.removeAll()
    }
}
