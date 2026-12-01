import AppKit
import Foundation

/// Owns the single reusable floating `LauncherPanel`, resolves cursor display & screen bounds,
/// manages focus restoration, and installs outside-click / deactivation monitors ONLY while visible.
@MainActor
public final class LauncherWindowController: NSObject, NSWindowDelegate {
    public var onDismissRequested: ((DismissReason) -> Void)?
    public var onBackRequested: (() -> Void)?
    public var onScreenParametersChanged: (() -> Void)?

    public let panel: LauncherPanel
    public let radialView: LauncherRadialView

    private let hostView: PanelHostView
    private let shadowPadding: CGFloat = 28

    private var globalMouseMonitor: Any?
    private var localKeyMonitor: Any?
    private var workspaceObservers: [NSObjectProtocol] = []
    private var appObservers: [NSObjectProtocol] = []

    private var previouslyActiveApp: NSRunningApplication?
    private var activeAnchorPoint: CGPoint = .zero
    private var currentScreenFrame: CGRect = .zero
    /// Set while the launcher stays open after opening an item ("Keep Orbital open after opening an item").
    private var launchHandoff: LaunchHandoff?

    public enum DismissReason: Equatable, Sendable {
        case escape
        case hotkeyToggle
        case centerCloseButton
        case clickedOutside
        case resignedFocus
        case launchedApplication
        case systemEvent
    }

    public override init() {
        let initialSize = NSSize(width: 320, height: 320)
        let pad: CGFloat = 28
        let initialWindowRect = NSRect(x: 0, y: 0, width: initialSize.width + pad * 2, height: initialSize.height + pad * 2)
        self.panel = LauncherPanel(contentRect: initialWindowRect)
        self.hostView = PanelHostView(frame: NSRect(origin: .zero, size: initialWindowRect.size))
        self.radialView = LauncherRadialView(frame: NSRect(x: pad, y: pad, width: initialSize.width, height: initialSize.height))
        super.init()

        hostView.addSubview(radialView)
        hostView.onClickOutside = { [weak self] in
            self?.onDismissRequested?(.clickedOutside)
        }

        panel.delegate = self
        panel.contentView = hostView
        panel.onEscapePressed = { [weak self] in
            self?.onDismissRequested?(.escape)
        }
        panel.onBackPressed = { [weak self] in
            self?.onBackRequested?()
        }
        panel.onKeyDown = { [weak self] event in
            self?.radialView.handleKeyDown(event) ?? false
        }
        radialView.onClickOutsideDisc = { [weak self] in
            self?.onDismissRequested?(.clickedOutside)
        }

        installSystemObservers()
    }

    deinit {
        // Explicit teardown() cleans up monitors and observers.
    }

    /// Resolves the display currently containing the mouse cursor (supports multi-display, mixed Retina, negative coordinates).
    public func targetScreenForCurrentCursor() -> (screen: NSScreen, cursorLocation: CGPoint)? {
        let mouse = NSEvent.mouseLocation
        // NSMouseInRect (unflipped) includes the top edge, where CGRect.contains would miss a cursor on the
        // topmost pixel row and fall back to the main display.
        if let containing = NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) }) {
            return (containing, mouse)
        }
        if let fallback = NSScreen.main ?? NSScreen.screens.first {
            return (fallback, CGPoint(x: fallback.visibleFrame.midX, y: fallback.visibleFrame.midY))
        }
        return nil
    }

    /// Positions and shows the reusable panel for an entrance animation.
    public func presentPanel(
        layout: PageLayoutResult,
        screen: NSScreen,
        anchorPoint: CGPoint,
        positionMode: OpeningPosition,
        capturePreviousApp: Bool,
        wingLayout: WidgetWingLayout? = nil
    ) {
        launchHandoff = nil
        if capturePreviousApp {
            let frontmost = NSWorkspace.shared.frontmostApplication
            if frontmost?.processIdentifier != ProcessInfo.processInfo.processIdentifier {
                previouslyActiveApp = frontmost
            }
        }

        currentScreenFrame = screen.visibleFrame
        let composedSize = wingLayout?.composedSize ?? layout.panelSize
        let panelOrigin: CGPoint
        if let wingLayout {
            panelOrigin = WidgetWingLayout.clampedComposedPanelOrigin(
                wingLayout: wingLayout,
                anchorPoint: anchorPoint,
                usableScreenFrame: screen.visibleFrame,
                positionMode: positionMode
            )
        } else {
            panelOrigin = RingLayoutEngine.clampedPanelOrigin(
                panelSize: layout.panelSize,
                anchorPoint: anchorPoint,
                usableScreenFrame: screen.visibleFrame,
                positionMode: positionMode
            )
        }
        let windowFrame = CGRect(
            x: panelOrigin.x - shadowPadding,
            y: panelOrigin.y - shadowPadding,
            width: composedSize.width + shadowPadding * 2,
            height: composedSize.height + shadowPadding * 2
        )
        activeAnchorPoint = CGPoint(x: windowFrame.midX, y: windowFrame.midY)

        panel.setFrame(windowFrame, display: false)
        hostView.frame = CGRect(origin: .zero, size: windowFrame.size)
        radialView.frame = CGRect(
            x: shadowPadding,
            y: shadowPadding,
            width: composedSize.width,
            height: composedSize.height
        )
        CATransaction.flush()

        NSApp.activate()
        panel.makeKeyAndOrderFront(nil)
        installVisibilityMonitors()
    }

    /// Updates panel geometry during a folder transition while keeping the launcher center anchored as closely as possible.
    ///
    /// The panel only ever grows while visible: the outgoing page is still animating at its old size, so shrinking
    /// the window up front would clip it. A larger-than-needed transparent window is harmless because the radial
    /// view centers the disc inside it and routes clicks outside the disc to dismissal. `presentPanel` sizes the
    /// window to fit again on the next open.
    public func updatePanelGeometryForFolderTransition(
        layout: PageLayoutResult,
        positionMode: OpeningPosition,
        wingLayout: WidgetWingLayout? = nil
    ) {
        let currentSize = radialView.frame.size
        let targetSize = wingLayout?.composedSize ?? layout.panelSize
        let discAreaSize = CGSize(
            width: max(currentSize.width, targetSize.width),
            height: max(currentSize.height, targetSize.height)
        )
        let usableFrame = currentVisibleFrameForPanel()
        let desiredAnchor = CGPoint(x: panel.frame.midX, y: panel.frame.midY)
        let discOrigin = RingLayoutEngine.clampedPanelOrigin(
            panelSize: discAreaSize,
            anchorPoint: desiredAnchor,
            usableScreenFrame: usableFrame,
            positionMode: positionMode == .displayCenter ? .displayCenter : .cursor
        )
        let windowFrame = CGRect(
            x: discOrigin.x - shadowPadding,
            y: discOrigin.y - shadowPadding,
            width: discAreaSize.width + shadowPadding * 2,
            height: discAreaSize.height + shadowPadding * 2
        )
        activeAnchorPoint = CGPoint(x: windowFrame.midX, y: windowFrame.midY)
        panel.setFrame(windowFrame, display: true)
        hostView.frame = CGRect(origin: .zero, size: windowFrame.size)
        radialView.frame = CGRect(
            x: shadowPadding,
            y: shadowPadding,
            width: discAreaSize.width,
            height: discAreaSize.height
        )
    }

    /// Finishes hiding the panel ONLY after exit animation completes, removing all temporary event monitors
    /// and restoring prior app focus when appropriate.
    public func finishHidingPanel(reason: DismissReason) {
        launchHandoff = nil
        removeVisibilityMonitors()
        radialView.prepareForHiddenState()
        panel.orderOut(nil)

        let shouldRestoreFocus: Bool
        switch reason {
        case .escape, .hotkeyToggle, .centerCloseButton:
            shouldRestoreFocus = true
        case .clickedOutside, .resignedFocus, .launchedApplication, .systemEvent:
            shouldRestoreFocus = false
        }

        let appToRestore = previouslyActiveApp
        previouslyActiveApp = nil

        if shouldRestoreFocus, let appToRestore, !appToRestore.isTerminated {
            appToRestore.activate()
        }
    }

    public func clearSavedPreviousAppForLaunch() {
        previouslyActiveApp = nil
    }

    /// Keeps the launcher on screen while `target` (the app that opens the item just launched) comes forward.
    ///
    /// Opening an item makes another app active, which would normally close the launcher (resign key / resign
    /// active). While a handoff is in progress those no longer close it: the opened app comes to the front under
    /// the ring, and the ring takes keyboard focus back (the panel is non-activating, so the opened app stays
    /// frontmost). Any *other* app becoming active (e.g. ⌘-Tab) still closes the launcher.
    public func beginLaunchHandoff(to target: LaunchHandoffTarget) {
        var handoff = launchHandoff ?? LaunchHandoff()
        handoff.add(target, now: Date())
        launchHandoff = handoff
    }

    /// Ends any launch handoff; called as the launcher starts closing so focus changes no longer pull it back.
    public func endLaunchHandoff() {
        launchHandoff = nil
    }

    var isLaunchHandoffActiveForTesting: Bool { launchHandoff != nil }

    /// Forgets the app to re-activate on dismiss if it is one of `processIdentifiers`
    /// (e.g. the user just hid or quit it from the context menu).
    public func clearSavedPreviousApp(ifProcessIdentifierIn processIdentifiers: Set<pid_t>) {
        if let pid = previouslyActiveApp?.processIdentifier, processIdentifiers.contains(pid) {
            previouslyActiveApp = nil
        }
    }

    public func teardown() {
        removeVisibilityMonitors()
        for obs in workspaceObservers {
            NSWorkspace.shared.notificationCenter.removeObserver(obs)
        }
        workspaceObservers.removeAll()
        for obs in appObservers {
            NotificationCenter.default.removeObserver(obs)
        }
        appObservers.removeAll()
        panel.orderOut(nil)
    }

    // MARK: - NSWindowDelegate

    public func windowDidResignKey(_ notification: Notification) {
        guard panel.isVisible else { return }
        if let handoff = launchHandoff {
            // The opened app took keyboard focus (e.g. showed its first window); take it back. Anything else that
            // takes focus is handled by the app-activation observer or the outside-click monitor.
            if let front = NSWorkspace.shared.frontmostApplication,
               handoff.accepts(bundleIdentifier: front.bundleIdentifier, bundlePath: front.bundleURL?.standardizedFileURL.path, now: Date()) {
                reclaimKeyFocus()
            }
            return
        }
        onDismissRequested?(.resignedFocus)
    }

    /// Makes the (non-activating) panel key again without activating Orbital, so typing and arrow keys keep
    /// driving the ring while the opened app stays frontmost underneath.
    private func reclaimKeyFocus() {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.launchHandoff != nil, self.panel.isVisible, !self.panel.isKeyWindow,
                  // A held button means a click elsewhere moved focus; the outside-click monitor closes the launcher.
                  NSEvent.pressedMouseButtons == 0 else { return }
            self.panel.makeKeyAndOrderFront(nil)
        }
    }

    private func handleApplicationActivated(processIdentifier: pid_t, bundleIdentifier: String?, bundlePath: String?) {
        guard panel.isVisible, let handoff = launchHandoff,
              processIdentifier != ProcessInfo.processInfo.processIdentifier else { return }
        if handoff.accepts(bundleIdentifier: bundleIdentifier, bundlePath: bundlePath, now: Date()) {
            reclaimKeyFocus()
        } else {
            onDismissRequested?(.resignedFocus)
        }
    }

    // MARK: - Event Monitors (Installed Only While Visible)

    private func installVisibilityMonitors() {
        if globalMouseMonitor == nil {
            globalMouseMonitor = NSEvent.addGlobalMonitorForEvents(
                matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]
            ) { [weak self] _ in
                Task { @MainActor in
                    self?.onDismissRequested?(.clickedOutside)
                }
            }
        }
    }

    private func removeVisibilityMonitors() {
        if let monitor = globalMouseMonitor {
            NSEvent.removeMonitor(monitor)
            globalMouseMonitor = nil
        }
        if let monitor = localKeyMonitor {
            NSEvent.removeMonitor(monitor)
            localKeyMonitor = nil
        }
    }

    private func installSystemObservers() {
        let nc = NotificationCenter.default
        appObservers.append(
            nc.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in
                    self?.onScreenParametersChanged?()
                }
            }
        )
        appObservers.append(
            nc.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in
                    // During a launch handoff Orbital is expected to stop being the active app.
                    guard let self, self.panel.isVisible, self.launchHandoff == nil else { return }
                    self.onDismissRequested?(.resignedFocus)
                }
            }
        )

        let wnc = NSWorkspace.shared.notificationCenter
        workspaceObservers.append(
            wnc.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] note in
                guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
                let pid = app.processIdentifier
                let bundleIdentifier = app.bundleIdentifier
                let bundlePath = app.bundleURL?.standardizedFileURL.path
                Task { @MainActor in
                    self?.handleApplicationActivated(processIdentifier: pid, bundleIdentifier: bundleIdentifier, bundlePath: bundlePath)
                }
            }
        )
        workspaceObservers.append(
            wnc.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in
                    self?.onDismissRequested?(.systemEvent)
                }
            }
        )
        workspaceObservers.append(
            wnc.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in
                    guard let self, self.panel.isVisible else { return }
                    self.onDismissRequested?(.systemEvent)
                }
            }
        )
    }

    private func currentVisibleFrameForPanel() -> CGRect {
        if let screen = panel.screen {
            return screen.visibleFrame
        }
        let center = CGPoint(x: panel.frame.midX, y: panel.frame.midY)
        if let matching = NSScreen.screens.first(where: { $0.frame.contains(center) }) {
            return matching.visibleFrame
        }
        return (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1280, height: 800)
    }
}

/// Transparent root host view inside `LauncherPanel` giving the circular drop shadow
/// unclipped room while routing clicks in the transparent margin to click-outside dismissal.
@MainActor
private final class PanelHostView: NSView {
    var onClickOutside: (() -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor
        layer?.masksToBounds = false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func mouseDown(with event: NSEvent) {
        onClickOutside?()
    }

    override func rightMouseDown(with event: NSEvent) {
        onClickOutside?()
    }
}
