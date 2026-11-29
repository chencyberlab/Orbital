import AppKit

/// Reusable, borderless, transparent floating panel for the Orbital radial launcher.
@MainActor
public final class LauncherPanel: NSPanel {
    public var onEscapePressed: (() -> Void)?
    public var onBackPressed: (() -> Void)?
    /// Offered every key press first (navigation, type-to-search); return `true` when handled.
    public var onKeyDown: ((NSEvent) -> Bool)?

    public init(contentRect: NSRect) {
        super.init(
            contentRect: contentRect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: true
        )

        self.isFloatingPanel = true
        self.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.floatingWindow)) + 1)
        self.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        self.isOpaque = false
        self.backgroundColor = .clear
        self.hasShadow = false
        self.isMovable = false
        self.isMovableByWindowBackground = false
        self.hidesOnDeactivate = false
        self.acceptsMouseMovedEvents = true
        self.becomesKeyOnlyIfNeeded = false
        self.isReleasedWhenClosed = false
        self.animationBehavior = .none
    }

    public override var canBecomeKey: Bool { true }
    public override var canBecomeMain: Bool { false }

    public override func cancelOperation(_ sender: Any?) {
        onEscapePressed?()
    }

    /// ⌘W (Window ▸ Close) dismisses the launcher instead of beeping on this borderless panel.
    public override func performClose(_ sender: Any?) {
        onEscapePressed?()
    }

    public override func keyDown(with event: NSEvent) {
        if onKeyDown?(event) == true {
            return
        }
        switch event.keyCode {
        case 53: // Escape
            onEscapePressed?()
        case 51: // Backspace / Delete -> step back if inside a folder
            onBackPressed?()
        default:
            // Unhandled keys are ignored quietly rather than beeping.
            break
        }
    }
}
