import AppKit
import SwiftUI

/// Hosts the native macOS Settings window while keeping Orbital an accessory/menu bar app (no Dock icon).
@MainActor
public final class SettingsWindowController: NSObject, NSWindowDelegate {
    private let model: OrbitalAppModel
    private var window: NSWindow?

    public init(model: OrbitalAppModel) {
        self.model = model
        super.init()
    }

    public func show(section: SettingsSection? = nil) {
        if let section {
            model.selectedSection = section
        }

        let win = ensureWindow()
        // Keep accessory policy (never switch to .regular, so no Dock icon appears).
        NSApp.setActivationPolicy(.accessory)
        NSApp.activate()
        win.makeKeyAndOrderFront(nil)
    }

    public func close() {
        window?.close()
    }

    private func ensureWindow() -> NSWindow {
        if let existing = window {
            return existing
        }

        let rootView = SettingsRootView(model: model)
        let hostingController = NSHostingController(rootView: rootView)

        let win = NSWindow(contentViewController: hostingController)
        win.title = "Orbital Settings"
        win.styleMask = [.titled, .closable, .miniaturizable, .resizable]
        win.setContentSize(NSSize(width: 1120, height: 680))
        win.minSize = NSSize(width: 960, height: 580)
        win.center()
        win.isReleasedWhenClosed = false
        win.delegate = self

        self.window = win
        return win
    }

    public func windowWillClose(_ notification: Notification) {
        // Ensure hotkey recording is never left suspended if the window closes unexpectedly.
        model.resumeHotkeyAfterRecording()
        // Persist pending slider edits, delete orphaned custom icons, and end the undo session.
        model.finalizeEditingSession()
        // Tear the SwiftUI hierarchy down once the close finishes: a menu bar app may run for weeks, and a
        // hidden Settings window would otherwise keep its views, preview icons and live widget telemetry alive.
        // Navigation state lives in the model, so reopening restores the same section.
        DispatchQueue.main.async { [weak self] in
            self?.releaseWindowIfHidden()
        }
    }

    /// Releases the closed Settings window and its content (also used on memory pressure). No-op while visible.
    public func releaseWindowIfHidden() {
        guard let window, !window.isVisible else { return }
        window.delegate = nil
        window.contentViewController = nil
        self.window = nil
    }

    var hasWindowForTesting: Bool { window != nil }

    /// Settings edits and the window's text fields share the model's undo history (Edit ▸ Undo / Redo).
    public func windowWillReturnUndoManager(_ window: NSWindow) -> UndoManager? {
        model.undoManager
    }
}
