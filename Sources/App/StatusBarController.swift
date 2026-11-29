import AppKit
import Foundation

/// Owns the macOS menu bar NSStatusItem and its native menu.
@MainActor
public final class StatusBarController: NSObject, NSMenuDelegate {
    public var onOpenOrbital: (() -> Void)?
    public var onManageRingsAndFolders: (() -> Void)?
    public var onOpenSettings: (() -> Void)?
    public var onToggleLaunchAtLogin: ((Bool) -> Void)?
    public var onAboutOrbital: (() -> Void)?
    public var onQuitOrbital: (() -> Void)?

    public var currentShortcutProvider: (() -> HotkeyConfiguration)?
    public var loginItemStateProvider: (() -> LoginItemState)?

    private let statusItem: NSStatusItem
    private let menu = NSMenu()
    private let openMenuItem = NSMenuItem()
    private let launchAtLoginItem = NSMenuItem()

    public override init() {
        self.statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        super.init()
        configureStatusItem()
        configureMenu()
    }

    public func refreshMenuState() {
        if let shortcut = currentShortcutProvider?() {
            openMenuItem.title = "Open Orbital (\(shortcut.displayString))"
        } else {
            openMenuItem.title = "Open Orbital"
        }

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
