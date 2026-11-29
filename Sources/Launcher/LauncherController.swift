import AppKit
import Foundation

/// Coordinates launcher state machine, folder navigation, layout computation, icon caching,
/// smooth GPU animations, rapid-toggle cancellation, and safe application launching.
@MainActor
public final class LauncherController {
    /// Opens Rings & Folders settings, selecting the given page when provided.
    public var onRequestOpenSettings: ((UUID?) -> Void)?

    public private(set) var stateMachine = LauncherStateMachine()
    public private(set) var navigator: FolderNavigator

    private var configuration: OrbitalConfiguration
    private let layoutEngine: RingLayoutEngine
    private let iconCache: IconCache
    private let applicationService: ApplicationService
    private let windowController: LauncherWindowController

    private var lastDismissReason: LauncherWindowController.DismissReason = .escape
    private var precomputedRootLayout: (bounds: CGRect, result: PageLayoutResult)?

    public init(
        configuration: OrbitalConfiguration,
        layoutEngine: RingLayoutEngine,
        iconCache: IconCache,
        applicationService: ApplicationService,
        windowController: LauncherWindowController? = nil
    ) {
        self.configuration = configuration
        self.layoutEngine = layoutEngine
        self.iconCache = iconCache
        self.applicationService = applicationService
        self.windowController = windowController ?? LauncherWindowController()
        self.navigator = FolderNavigator(rootID: configuration.root.id)

        bindCallbacks()
        warmUpForConfiguration()
    }

    public func updateConfiguration(_ newConfiguration: OrbitalConfiguration) {
        let wasVisible = stateMachine.isVisibleOrAnimating
        self.configuration = newConfiguration
        navigator.reconcile(with: newConfiguration.root)
        precomputedRootLayout = nil
        warmUpForConfiguration()

        // If configuration is edited while launcher is visible, refresh coherently on the active page.
        if wasVisible && stateMachine.state != .closing {
            refreshVisiblePageCoherently()
        }
    }

    /// Toggles the launcher cleanly, safely reversing any in-flight open/close animation.
    public func toggle() {
        switch stateMachine.toggleAction() {
        case .open:
            open()
        case .close:
            dismiss(reason: .hotkeyToggle)
        }
    }

    public func open() {
        let wasClosing = (stateMachine.state == .closing)
        guard let target = windowController.targetScreenForCurrentCursor() else { return }

        if !wasClosing && configuration.behavior.resetToRootOnDismiss {
            navigator.resetToRoot(rootID: configuration.root.id)
        }
        navigator.reconcile(with: configuration.root)

        let activePage = navigator.currentPage(in: configuration.root)
        let layout = computeLayout(for: activePage, visibleBounds: target.screen.visibleFrame)
        let token = stateMachine.beginOpen()
        let motion = AccessibilitySupport.effectiveMotionStyle(for: configuration.appearance)

        if !wasClosing {
            windowController.radialView.render(
                layout: layout,
                page: activePage,
                appearance: configuration.appearance,
                showTooltips: configuration.behavior.showTooltips,
                isAtRoot: navigator.isAtRoot,
                iconCache: iconCache,
                applicationService: applicationService,
                magneticSelection: configuration.behavior.magneticSelection,
                breadcrumbTitle: breadcrumbTitle()
            )
            windowController.radialView.prepareForEntrance(motion: motion)
            windowController.presentPanel(
                layout: layout,
                screen: target.screen,
                anchorPoint: target.cursorLocation,
                positionMode: configuration.behavior.openingPosition,
                capturePreviousApp: true
            )
        }

        windowController.radialView.animateOpen(motion: motion) { [weak self] in
            self?.stateMachine.completeOpen(token: token)
        }
    }

    public func dismiss(reason: LauncherWindowController.DismissReason) {
        guard let token = stateMachine.beginClose() else { return }
        lastDismissReason = reason

        if reason == .launchedApplication {
            windowController.clearSavedPreviousAppForLaunch()
        }

        let motion = AccessibilitySupport.effectiveMotionStyle(for: configuration.appearance)
        windowController.radialView.animateClose(motion: motion) { [weak self] in
            guard let self else { return }
            guard self.stateMachine.completeClose(token: token) else {
                // Stale close completion handler (launcher was re-opened before exit finished): NEVER hide!
                return
            }
            self.windowController.finishHidingPanel(reason: self.lastDismissReason)
            if self.configuration.behavior.resetToRootOnDismiss {
                self.navigator.resetToRoot(rootID: self.configuration.root.id)
            }
        }
    }

    public func teardown() {
        stateMachine.forceHide()
        windowController.teardown()
    }

    // MARK: - Navigation & Item Activation

    private func handleItemActivated(_ item: OrbitalItem) {
        guard stateMachine.allowsItemActivation else { return }

        switch item.kind {
        case .application(let reference):
            launchApplication(reference)
        case .folder(let folderPage):
            openFolder(folderPage)
        }
    }

    private func openFolder(_ folderPage: OrbitalPage) {
        guard navigator.push(folderPageID: folderPage.id, in: configuration.root) else { return }
        iconCache.prewarm(page: folderPage, maxItems: 36)
        transitionToCurrentPage(direction: .forward)
    }

    private func handleCenterControlActivated() {
        guard stateMachine.allowsItemActivation else { return }
        if navigator.isAtRoot {
            dismiss(reason: .centerCloseButton)
        } else {
            stepBack()
        }
    }

    private func stepBack() {
        guard stateMachine.allowsItemActivation, !navigator.isAtRoot else { return }
        guard navigator.pop() != nil else { return }
        transitionToCurrentPage(direction: .backward)
    }

    private func transitionToCurrentPage(direction: FolderTransitionDirection) {
        guard let token = stateMachine.beginFolderTransition() else { return }
        let page = navigator.currentPage(in: configuration.root)
        let screenBounds = windowController.panel.screen?.visibleFrame
            ?? NSScreen.main?.visibleFrame
            ?? CGRect(x: 0, y: 0, width: 1280, height: 800)

        let layout = computeLayout(for: page, visibleBounds: screenBounds)
        windowController.updatePanelGeometryForFolderTransition(
            layout: layout,
            positionMode: configuration.behavior.openingPosition
        )

        let motion = AccessibilitySupport.effectiveMotionStyle(for: configuration.appearance)
        windowController.radialView.animateFolderTransition(
            to: layout,
            page: page,
            appearance: configuration.appearance,
            showTooltips: configuration.behavior.showTooltips,
            isAtRoot: navigator.isAtRoot,
            direction: direction,
            motion: motion,
            iconCache: iconCache,
            applicationService: applicationService,
            magneticSelection: configuration.behavior.magneticSelection,
            breadcrumbTitle: breadcrumbTitle()
        ) { [weak self] in
            self?.stateMachine.completeFolderTransition(token: token)
        }
    }

    private func launchApplication(_ reference: ApplicationReference) {
        let resolution = applicationService.resolve(reference)
        guard resolution.isAvailable else {
            let pageContainingItem = navigator.currentPageID
            stateMachine.forceHide()
            windowController.finishHidingPanel(reason: .systemEvent)
            if configuration.behavior.resetToRootOnDismiss {
                navigator.resetToRoot(rootID: configuration.root.id)
            }
            presentMissingApplicationAlert(reference: reference, resolution: resolution, pageID: pageContainingItem)
            return
        }

        // Launch immediately without waiting for exit animation; do not restore old app over the launched app.
        windowController.clearSavedPreviousAppForLaunch()
        applicationService.launch(reference) { [weak self] result in
            if case .failure(let error) = result {
                self?.presentLaunchErrorAlert(error: error)
            }
        }
        dismiss(reason: .launchedApplication)
    }

    private func presentMissingApplicationAlert(reference: ApplicationReference, resolution: ApplicationResolution, pageID: UUID) {
        let reason: String
        if case .missing(let msg) = resolution {
            reason = msg
        } else {
            reason = "The application could not be found."
        }

        NSApp.activate()
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "“\(reference.name)” Could Not Be Found"
        alert.informativeText = "\(reason)\n\nIts entry in Orbital has been preserved so you can repair or remove it in Rings & Folders settings."
        alert.addButton(withTitle: "Open Settings…")
        alert.addButton(withTitle: "OK")
        if alert.runModal() == .alertFirstButtonReturn {
            onRequestOpenSettings?(pageID)
        }
    }

    private func presentLaunchErrorAlert(error: ApplicationLaunchError) {
        NSApp.activate()
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Could Not Open Application"
        alert.informativeText = error.localizedDescription
        alert.addButton(withTitle: "OK")
        alert.runModal()
    }

    // MARK: - Helpers

    private func bindCallbacks() {
        windowController.onDismissRequested = { [weak self] reason in
            self?.dismiss(reason: reason)
        }
        windowController.onBackRequested = { [weak self] in
            self?.stepBack()
        }
        windowController.onScreenParametersChanged = { [weak self] in
            guard let self else { return }
            self.precomputedRootLayout = nil
            if self.stateMachine.isVisibleOrAnimating {
                self.dismiss(reason: .systemEvent)
            }
        }
        windowController.radialView.onItemActivated = { [weak self] item in
            self?.handleItemActivated(item)
        }
        windowController.radialView.onCenterControlActivated = { [weak self] in
            self?.handleCenterControlActivated()
        }
        windowController.radialView.onRequestEditSettings = { [weak self] in
            guard let self else { return }
            let pageID = self.navigator.currentPageID
            self.dismiss(reason: .systemEvent)
            self.onRequestOpenSettings?(pageID)
        }
        windowController.radialView.contextMenuProvider = { [weak self] item in
            guard let self, self.stateMachine.allowsItemActivation else { return nil }
            return self.makeContextMenu(for: item)
        }
    }

    private func warmUpForConfiguration() {
        iconCache.prewarm(page: configuration.root, maxItems: 48)
        if let screen = NSScreen.main ?? NSScreen.screens.first {
            let bounds = screen.visibleFrame
            let result = layoutEngine.layout(
                page: configuration.root,
                appearance: configuration.appearance,
                availableBounds: bounds
            )
            precomputedRootLayout = (bounds, result)
        }
    }

    private func computeLayout(for page: OrbitalPage, visibleBounds: CGRect) -> PageLayoutResult {
        if page.id == configuration.root.id,
           let cached = precomputedRootLayout,
           cached.bounds == visibleBounds {
            return cached.result
        }
        let result = layoutEngine.layout(
            page: page,
            appearance: configuration.appearance,
            availableBounds: visibleBounds
        )
        if page.id == configuration.root.id {
            precomputedRootLayout = (visibleBounds, result)
        }
        return result
    }

    private func refreshVisiblePageCoherently() {
        let page = navigator.currentPage(in: configuration.root)
        let bounds = windowController.panel.screen?.visibleFrame
            ?? NSScreen.main?.visibleFrame
            ?? CGRect(x: 0, y: 0, width: 1280, height: 800)
        let layout = computeLayout(for: page, visibleBounds: bounds)
        windowController.updatePanelGeometryForFolderTransition(
            layout: layout,
            positionMode: configuration.behavior.openingPosition
        )
        windowController.radialView.render(
            layout: layout,
            page: page,
            appearance: configuration.appearance,
            showTooltips: configuration.behavior.showTooltips,
            isAtRoot: navigator.isAtRoot,
            iconCache: iconCache,
            applicationService: applicationService,
            magneticSelection: configuration.behavior.magneticSelection,
            breadcrumbTitle: breadcrumbTitle()
        )
    }

    /// Folder path below Root, e.g. "Work › Design"; nil at Root.
    private func breadcrumbTitle() -> String? {
        let names = navigator.breadcrumbs(in: configuration.root).dropFirst().map(\.name)
        return names.isEmpty ? nil : names.joined(separator: " › ")
    }

    // MARK: - Context Menu

    /// Builds the right-click menu for an item (internal for tests; the launcher only shows it while interactive).
    func makeContextMenu(for item: OrbitalItem) -> NSMenu? {
        let menu = NSMenu()
        menu.autoenablesItems = false
        let pageID = navigator.currentPageID

        switch item.kind {
        case .folder(let folderPage):
            menu.addItem(ActionMenuItem(title: "Open Folder", symbolName: "folder") { [weak self] in
                self?.handleItemActivated(item)
            })
            menu.addItem(.separator())
            menu.addItem(ActionMenuItem(title: "Edit “\(folderPage.name)” in Settings…", symbolName: "slider.horizontal.3") { [weak self] in
                self?.dismiss(reason: .systemEvent)
                self?.onRequestOpenSettings?(folderPage.id)
            })

        case .application(let reference):
            let resolution = applicationService.resolve(reference)
            guard let url = resolution.resolvedURL else {
                menu.addItem(ActionMenuItem(title: "Repair “\(reference.name)” in Settings…", symbolName: "wrench.and.screwdriver") { [weak self] in
                    self?.dismiss(reason: .systemEvent)
                    self?.onRequestOpenSettings?(pageID)
                })
                return menu
            }
            let running = Self.runningApplications(matching: reference, resolvedURL: url)

            menu.addItem(ActionMenuItem(title: running.isEmpty ? "Open" : "Switch To", symbolName: "arrow.up.forward.app") { [weak self] in
                self?.handleItemActivated(item)
            })
            menu.addItem(ActionMenuItem(title: "Show in Finder", symbolName: "folder") { [weak self] in
                self?.dismiss(reason: .launchedApplication)
                NSWorkspace.shared.activateFileViewerSelecting([url])
            })
            if !running.isEmpty {
                menu.addItem(.separator())
                let pids = Set(running.map(\.processIdentifier))
                menu.addItem(ActionMenuItem(title: "Hide", symbolName: "eye.slash") { [weak self] in
                    running.forEach { $0.hide() }
                    self?.windowController.clearSavedPreviousApp(ifProcessIdentifierIn: pids)
                    self?.dismiss(reason: .escape)
                })
                menu.addItem(ActionMenuItem(title: "Quit", symbolName: "xmark.circle") { [weak self] in
                    running.forEach { $0.terminate() }
                    self?.windowController.clearSavedPreviousApp(ifProcessIdentifierIn: pids)
                    self?.dismiss(reason: .escape)
                })
            }
            menu.addItem(.separator())
            menu.addItem(ActionMenuItem(title: "Edit in Settings…", symbolName: "slider.horizontal.3") { [weak self] in
                self?.dismiss(reason: .systemEvent)
                self?.onRequestOpenSettings?(pageID)
            })
        }
        return menu
    }

    private static func runningApplications(matching reference: ApplicationReference, resolvedURL: URL) -> [NSRunningApplication] {
        let resolvedPath = resolvedURL.standardizedFileURL.path
        return NSWorkspace.shared.runningApplications.filter { app in
            guard !app.isTerminated else { return false }
            if let bundleID = reference.bundleIdentifier, !bundleID.isEmpty, app.bundleIdentifier == bundleID {
                return true
            }
            return app.bundleURL?.standardizedFileURL.path == resolvedPath
        }
    }
}

/// Menu item that runs a closure (the item is its own target; the menu retains it while shown).
@MainActor
final class ActionMenuItem: NSMenuItem {
    private let handler: () -> Void

    init(title: String, symbolName: String? = nil, handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(performHandler), keyEquivalent: "")
        target = self
        if let symbolName {
            image = NSImage(systemSymbolName: symbolName, accessibilityDescription: nil)
        }
    }

    @available(*, unavailable)
    required init(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    @objc private func performHandler() {
        handler()
    }
}
