import AppKit
import Foundation

/// Application delegate and dependency root for Orbital.
/// Maintains accessory/menu-bar-only lifecycle, registers global hotkey, coordinates launcher & settings,
/// and tears down hotkeys/monitors cleanly on quit.
@MainActor
public final class AppController: NSObject, NSApplicationDelegate {
    private var configStore: ConfigurationStore!
    private var applicationService: ApplicationService!
    private var shortcutService: ShortcutService!
    private var iconCache: IconCache!
    private var layoutEngine: RingLayoutEngine!
    private var hotkeyManager: HotkeyManager!
    private var loginItemService: LoginItemService!
    private var appModel: OrbitalAppModel!
    private var launcherController: LauncherController!
    private var settingsWindowController: SettingsWindowController!
    private var statusBarController: StatusBarController!
    private var signalSources: [DispatchSourceSignal] = []
    private var memoryPressureSource: DispatchSourceMemoryPressure?
    private var activationObserver: NSObjectProtocol?
    private let configDirectory: URL?

    /// - Parameter configDirectory: Directory already resolved (and locked) by `main.swift`; `nil` resolves it here.
    public init(configDirectory: URL? = nil) {
        self.configDirectory = configDirectory
        super.init()
    }

    public func applicationDidFinishLaunching(_ notification: Notification) {
        // Ensure Orbital remains a menu bar accessory app with no Dock icon or Cmd-Tab entry.
        NSApp.setActivationPolicy(.accessory)
        // Standard key equivalents (copy/paste/undo/close) are routed through the main menu.
        NSApp.mainMenu = MainMenuBuilder.makeMainMenu(
            target: self,
            aboutAction: #selector(handleAboutMenuItem),
            settingsAction: #selector(handleSettingsMenuItem)
        )

        configStore = ConfigurationStore(configDirectory: configDirectory)
        let loadReport = configStore.load()
        // Clear icon files orphaned by a quit/crash while an editor held an unsaved icon (e.g. a fetched site
        // icon). Skipped when the configuration is a recovery fallback, whose icons the user may still restore.
        if !loadReport.recoveredFromCorruption && !loadReport.savedByNewerVersion {
            configStore.removeOrphanedCustomIcons(referencedBy: loadReport.configuration)
        }

        applicationService = ApplicationService()
        shortcutService = ShortcutService()
        iconCache = IconCache(applicationService: applicationService, configStore: configStore, shortcutService: shortcutService)
        layoutEngine = RingLayoutEngine()
        hotkeyManager = HotkeyManager()
        loginItemService = LoginItemService()

        appModel = OrbitalAppModel(
            loadReport: loadReport,
            configStore: configStore,
            hotkeyManager: hotkeyManager,
            loginItemService: loginItemService,
            applicationService: applicationService,
            shortcutService: shortcutService,
            iconCache: iconCache,
            layoutEngine: layoutEngine
        )

        launcherController = LauncherController(
            configuration: appModel.configuration,
            layoutEngine: layoutEngine,
            iconCache: iconCache,
            applicationService: applicationService,
            shortcutService: shortcutService
        )

        settingsWindowController = SettingsWindowController(model: appModel)
        statusBarController = StatusBarController()

        wireCallbacks()
        observeDuplicateLaunches()
        registerInitialHotkey()
        installTerminationSignalHandlers()
        installMemoryPressureHandler()
        statusBarController.refreshMenuState()

        if loadReport.recoveredFromCorruption {
            presentCorruptionRecoveryNotice(loadReport)
        } else if !loadReport.repairNotes.isEmpty {
            presentRepairNotice(loadReport)
        } else if loadReport.createdDefault {
            presentWelcome()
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

    // MARK: - Main Menu Actions

    @objc private func handleAboutMenuItem() {
        settingsWindowController?.show(section: .about)
    }

    @objc private func handleSettingsMenuItem() {
        settingsWindowController?.show(section: .general)
    }

    // MARK: - Wiring

    private func wireCallbacks() {
        hotkeyManager.onHotKeyPressed = { [weak self] in
            // Make sure edits still being coalesced (e.g. a slider just released) are visible in the launcher.
            self?.appModel.flushPendingChanges()
            self?.launcherController.toggle()
        }

        // A network file shortcut finished its background check: let Settings rows show missing/available.
        // (The launcher picks the new status up the next time it opens.)
        shortcutService.onSlowPathStatusChanged = { [weak self] in
            self?.appModel?.objectWillChange.send()
        }

        appModel.onConfigurationCommitted = { [weak self] updatedConfig in
            self?.launcherController.updateConfiguration(updatedConfig)
            self?.statusBarController.refreshMenuState()
        }

        launcherController.onRequestOpenSettings = { [weak self] pageID in
            guard let self else { return }
            if let pageID, FolderNavigator.findPage(id: pageID, in: self.appModel.configuration.root) != nil {
                self.appModel.selectedPageID = pageID
            }
            self.settingsWindowController.show(section: .ringsAndFolders)
        }
        launcherController.onRequestOpenWidgetsSettings = { [weak self] in
            self?.settingsWindowController.show(section: .widgets)
        }

        statusBarController.hotkeyStatusProvider = { [weak self] in
            self?.hotkeyManager.status ?? .unregistered
        }
        statusBarController.loginItemStateProvider = { [weak self] in
            self?.appModel.refreshLoginItemState()
            return self?.appModel.loginItemState ?? .disabled
        }
        statusBarController.onOpenOrbital = { [weak self] in
            self?.appModel.flushPendingChanges()
            self?.launcherController.open()
        }
        statusBarController.onFixShortcut = { [weak self] in
            self?.settingsWindowController.show(section: .shortcut)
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

    /// A second launch against the same configuration exits immediately and posts this notification,
    /// so launching Orbital again still opens the launcher (like re-opening the app from Finder).
    private func observeDuplicateLaunches() {
        activationObserver = DistributedNotificationCenter.default().addObserver(
            forName: SingleInstanceLock.activateRunningInstanceNotification,
            object: configStore.configDirectory.standardizedFileURL.path,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.launcherController.open()
            }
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
        let alert = NSAlert()
        alert.alertStyle = .warning
        if report.savedByNewerVersion {
            let writer = report.newerVersionName.map { "Orbital \($0)" } ?? "a newer version of Orbital"
            alert.messageText = "Configuration Is From a Newer Version of Orbital"
            alert.informativeText = "Your configuration was saved by \(writer) and can't be opened by this one (Orbital \(OrbitalVersion.current)). It has been left untouched and won't be overwritten: Orbital is using starter defaults for now. Update Orbital to get your setup back."
        } else {
            alert.messageText = "Orbital Configuration Was Recovered"
            alert.informativeText = "Your previous configuration file could not be read and was backed up safely. Starter defaults have been loaded.\(backupInfo)"
        }
        presentStartupAlert(alert)
    }

    private func presentRepairNotice(_ report: ConfigurationLoadReport) {
        let maxListed = 6
        var lines = report.repairNotes.prefix(maxListed).map { "• \($0)" }
        if report.repairNotes.count > maxListed {
            lines.append("• …and \(report.repairNotes.count - maxListed) more.")
        }
        let backupInfo = report.preRepairBackupPath.map { "\n\nOriginal file kept at:\n\($0)" } ?? ""
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = "Orbital Fixed Some Invalid Settings"
        alert.informativeText = "Everything else in your configuration was kept.\n\n" + lines.joined(separator: "\n") + backupInfo
        presentStartupAlert(alert)
    }

    /// First launch only: Orbital has no Dock icon or window, so explain where it lives and how to open it.
    private func presentWelcome() {
        let shortcutHint: String
        if case .registered(let hotkey) = hotkeyManager.status {
            shortcutHint = "Press \(hotkey.displayString) from any app to open it around your cursor."
        } else {
            shortcutHint = "Click the ring icon in the menu bar to open it, and set a shortcut in Settings."
        }
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.icon = NSApp.applicationIconImage
        alert.messageText = "Orbital Is Ready"
        alert.informativeText = """
        Orbital lives in your menu bar (look for the ring icon) and stays out of the Dock.

        \(shortcutHint) Click an app, or just start typing to find one. Right-click an icon for more actions.
        """
        alert.addButton(withTitle: "Try It Now")
        alert.addButton(withTitle: "Customize…")
        alert.addButton(withTitle: "Later")
        NSApp.activate()
        switch alert.runModal() {
        case .alertFirstButtonReturn:
            launcherController.open()
        case .alertSecondButtonReturn:
            settingsWindowController.show(section: .ringsAndFolders)
        default:
            break
        }
    }

    private func presentStartupAlert(_ alert: NSAlert) {
        NSApp.activate()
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

    /// Swift frees memory deterministically (ARC), so there is nothing to "garbage collect"; but when macOS
    /// signals memory pressure Orbital gives back everything it can rebuild on demand: icon and symbol caches,
    /// rendered masks, the Settings picker cache and a closed Settings window.
    private func installMemoryPressureHandler() {
        let source = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .main)
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                self?.handleMemoryPressure()
            }
        }
        source.resume()
        memoryPressureSource = source
    }

    func handleMemoryPressure() {
        launcherController?.purgeCachesForMemoryPressure()
        appModel?.purgeCachesForMemoryPressure()
        settingsWindowController?.releaseWindowIfHidden()
    }

    private func teardown() {
        memoryPressureSource?.cancel()
        memoryPressureSource = nil
        appModel?.finalizeEditingSession()
        hotkeyManager?.unregisterAll()
        launcherController?.teardown()
        settingsWindowController?.close()
        statusBarController?.teardown()
        for source in signalSources {
            source.cancel()
        }
        signalSources.removeAll()
        if let activationObserver {
            DistributedNotificationCenter.default().removeObserver(activationObserver)
            self.activationObserver = nil
        }
    }
}
