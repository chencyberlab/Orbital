import AppKit
import Foundation

/// Menu titles derived from the *actual* hotkey registration state (not merely the configured shortcut).
public struct ShortcutMenuPresentation: Equatable, Sendable {
    public let openTitle: String
    /// Non-nil when the global shortcut is not working; shown as an actionable menu item.
    public let warningTitle: String?
}

/// Owns the macOS menu bar NSStatusItem and its native menu.
@MainActor
public final class StatusBarController: NSObject, NSMenuDelegate {
    public var onOpenOrbital: (() -> Void)?
    public var onManageRingsAndFolders: (() -> Void)?
    public var onOpenSettings: (() -> Void)?
    public var onFixShortcut: (() -> Void)?
    public var onToggleLaunchAtLogin: ((Bool) -> Void)?
    public var onAboutOrbital: (() -> Void)?
    public var onQuitOrbital: (() -> Void)?

    public var hotkeyStatusProvider: (() -> HotkeyRegistrationStatus)?
    public var loginItemStateProvider: (() -> LoginItemState)?

    private let statusItem: NSStatusItem
    private let menu = NSMenu()
    private let openMenuItem = NSMenuItem()
    private let shortcutWarningItem = NSMenuItem()
    private let launchAtLoginItem = NSMenuItem()

    public override init() {
        self.statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        super.init()
        configureStatusItem()
        configureMenu()
    }

    public static func shortcutMenuPresentation(for status: HotkeyRegistrationStatus) -> ShortcutMenuPresentation {
        switch status {
        case .registered(let active):
            return ShortcutMenuPresentation(openTitle: "Open Orbital (\(active.displayString))", warningTitle: nil)
        case .suspendedForRecording:
            return ShortcutMenuPresentation(openTitle: "Open Orbital", warningTitle: nil)
        case .failed(let hotkey, _):
            return ShortcutMenuPresentation(
                openTitle: "Open Orbital",
                warningTitle: "Shortcut \(hotkey.displayString) Unavailable — Change…"
            )
        case .unregistered:
            return ShortcutMenuPresentation(openTitle: "Open Orbital", warningTitle: "No Global Shortcut — Set One…")
        }
    }

    public func refreshMenuState() {
        let presentation = Self.shortcutMenuPresentation(for: hotkeyStatusProvider?() ?? .unregistered)
        openMenuItem.title = presentation.openTitle
        shortcutWarningItem.title = presentation.warningTitle ?? ""
        shortcutWarningItem.isHidden = presentation.warningTitle == nil
        statusItem.button?.toolTip = presentation.warningTitle == nil ? "Orbital" : "Orbital — global shortcut unavailable"

        if let loginState = loginItemStateProvider?() {
            launchAtLoginItem.state = loginState.isToggleOn ? .on : .off
            if case .unavailable = loginState {
                launchAtLoginItem.isEnabled = false
            } else {
                launchAtLoginItem.isEnabled = true
            }
        }
    }

    public func teardown() {
        NSStatusBar.system.removeStatusItem(statusItem)
    }

    // MARK: - NSMenuDelegate

    public func menuNeedsUpdate(_ menu: NSMenu) {
        refreshMenuState()
    }

    // MARK: - Private Setup

    private func configureStatusItem() {
        if let button = statusItem.button {
            let icon = OrbitalSymbols.makeStatusBarIcon()
            icon.isTemplate = true
            button.image = icon
            button.imagePosition = .imageOnly
            button.toolTip = "Orbital"
            button.setAccessibilityLabel("Orbital")
        }
    }

    private func configureMenu() {
        menu.delegate = self

        openMenuItem.title = "Open Orbital"
        openMenuItem.target = self
        openMenuItem.action = #selector(handleOpenOrbital)
        menu.addItem(openMenuItem)

        shortcutWarningItem.target = self
        shortcutWarningItem.action = #selector(handleFixShortcut)
        shortcutWarningItem.image = NSImage(systemSymbolName: "exclamationmark.triangle", accessibilityDescription: "Warning")
        shortcutWarningItem.isHidden = true
        menu.addItem(shortcutWarningItem)

        menu.addItem(.separator())

        let manageItem = NSMenuItem(
            title: "Manage Rings & Folders…",
            action: #selector(handleManageRingsAndFolders),
            keyEquivalent: ""
        )
        manageItem.target = self
        menu.addItem(manageItem)

        let settingsItem = NSMenuItem(
            title: "Settings…",
            action: #selector(handleOpenSettings),
            keyEquivalent: ","
        )
        settingsItem.target = self
        menu.addItem(settingsItem)

        launchAtLoginItem.title = "Launch at Login"
        launchAtLoginItem.target = self
        launchAtLoginItem.action = #selector(handleToggleLaunchAtLogin)
        launchAtLoginItem.state = .off
        menu.addItem(launchAtLoginItem)

        menu.addItem(.separator())

        let aboutItem = NSMenuItem(
            title: "About Orbital",
            action: #selector(handleAboutOrbital),
            keyEquivalent: ""
        )
        aboutItem.target = self
        menu.addItem(aboutItem)

        let quitItem = NSMenuItem(
            title: "Quit Orbital",
            action: #selector(handleQuitOrbital),
            keyEquivalent: "q"
        )
        quitItem.target = self
        menu.addItem(quitItem)

        statusItem.menu = menu
    }

    @objc private func handleOpenOrbital() {
        onOpenOrbital?()
    }

    @objc private func handleFixShortcut() {
        onFixShortcut?()
    }

    @objc private func handleManageRingsAndFolders() {
        onManageRingsAndFolders?()
    }

    @objc private func handleOpenSettings() {
        onOpenSettings?()
    }

    @objc private func handleToggleLaunchAtLogin() {
        let nextEnabled = (launchAtLoginItem.state != .on)
        onToggleLaunchAtLogin?(nextEnabled)
        refreshMenuState()
    }

    @objc private func handleAboutOrbital() {
        onAboutOrbital?()
    }

    @objc private func handleQuitOrbital() {
        onQuitOrbital?()
    }
}
