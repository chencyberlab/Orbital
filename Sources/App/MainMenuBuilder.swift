import AppKit

/// Builds the application's main menu.
///
/// Orbital is an `LSUIElement` agent, but AppKit still routes standard key equivalents
/// (⌘C, ⌘V, ⌘X, ⌘A, ⌘Z, ⌘W, ⌘Q, …) through `NSApp.mainMenu`. Without these items, copy/paste,
/// undo, and Close Window silently do nothing in the Settings window's text fields.
@MainActor
public enum MainMenuBuilder {
    /// - Parameters:
    ///   - target: Receiver for the app-specific About and Settings actions.
    ///   - aboutAction: Selector invoked for "About Orbital".
    ///   - settingsAction: Selector invoked for "Settings…" (⌘,).
    public static func makeMainMenu(target: AnyObject?, aboutAction: Selector, settingsAction: Selector) -> NSMenu {
        let mainMenu = NSMenu(title: "Main Menu")
        mainMenu.addItem(submenuItem(makeAppMenu(target: target, aboutAction: aboutAction, settingsAction: settingsAction)))
        mainMenu.addItem(submenuItem(makeEditMenu()))
        mainMenu.addItem(submenuItem(makeWindowMenu()))
        return mainMenu
    }

    private static func submenuItem(_ submenu: NSMenu) -> NSMenuItem {
        let item = NSMenuItem(title: submenu.title, action: nil, keyEquivalent: "")
        item.submenu = submenu
        return item
    }

    private static func makeAppMenu(target: AnyObject?, aboutAction: Selector, settingsAction: Selector) -> NSMenu {
        let menu = NSMenu(title: "Orbital")

        let about = NSMenuItem(title: "About Orbital", action: aboutAction, keyEquivalent: "")
        about.target = target
        menu.addItem(about)
        menu.addItem(.separator())

        let settings = NSMenuItem(title: "Settings…", action: settingsAction, keyEquivalent: ",")
        settings.target = target
        menu.addItem(settings)
        menu.addItem(.separator())

        menu.addItem(NSMenuItem(title: "Hide Orbital", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h"))
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Quit Orbital", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        return menu
    }

    private static func makeEditMenu() -> NSMenu {
        let menu = NSMenu(title: "Edit")
        menu.addItem(NSMenuItem(title: "Undo", action: Selector(("undo:")), keyEquivalent: "z"))
        let redo = NSMenuItem(title: "Redo", action: Selector(("redo:")), keyEquivalent: "z")
        redo.keyEquivalentModifierMask = [.command, .shift]
        menu.addItem(redo)
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x"))
        menu.addItem(NSMenuItem(title: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c"))
        menu.addItem(NSMenuItem(title: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v"))
        menu.addItem(NSMenuItem(title: "Delete", action: #selector(NSText.delete(_:)), keyEquivalent: ""))
        menu.addItem(NSMenuItem(title: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a"))
        return menu
    }

    private static func makeWindowMenu() -> NSMenu {
        let menu = NSMenu(title: "Window")
        menu.addItem(NSMenuItem(title: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w"))
        menu.addItem(NSMenuItem(title: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m"))
        return menu
    }
}
