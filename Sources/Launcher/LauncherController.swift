import AppKit
import Foundation

/// Coordinates launcher state machine, folder navigation, layout computation, icon caching,
/// smooth GPU animations, rapid-toggle cancellation, and safe application launching.
@MainActor
public final class LauncherController {
    /// Opens Rings & Folders settings, selecting the given page when provided.
    public var onRequestOpenSettings: ((UUID?) -> Void)?
    /// Opens the Side Widgets settings section directly (e.g. from the widget Quick Bar's `•••` button).
    public var onRequestOpenWidgetsSettings: (() -> Void)?

    public private(set) var stateMachine = LauncherStateMachine()
    public private(set) var navigator: FolderNavigator

    private var configuration: OrbitalConfiguration
    private let layoutEngine: RingLayoutEngine
    private let iconCache: IconCache
    private let applicationService: ApplicationService
    private let shortcutService: ShortcutService
    private let windowController: LauncherWindowController
    private let telemetryService: SystemWidgetTelemetryService

    private var lastDismissReason: LauncherWindowController.DismissReason = .escape
    private var precomputedRootLayout: (bounds: CGRect, result: PageLayoutResult)?
    private var activeWingSide: WidgetHorizontalSide = .right
    private var latestTelemetry: SystemTelemetrySnapshot = .placeholder

    public init(
        configuration: OrbitalConfiguration,
        layoutEngine: RingLayoutEngine,
        iconCache: IconCache,
        applicationService: ApplicationService,
        shortcutService: ShortcutService = ShortcutService(),
        windowController: LauncherWindowController? = nil,
        telemetryService: SystemWidgetTelemetryService? = nil
    ) {
        self.configuration = configuration
        self.layoutEngine = layoutEngine
        self.iconCache = iconCache
        self.applicationService = applicationService
        self.shortcutService = shortcutService
        self.windowController = windowController ?? LauncherWindowController()
        self.telemetryService = telemetryService ?? SystemWidgetTelemetryService()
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
        let ringBounds = effectiveRingBounds(for: target.screen.visibleFrame)
        let layout = computeLayout(for: activePage, visibleBounds: ringBounds)
        let wingLayout = buildWingLayout(
            for: layout,
            anchorPoint: target.cursorLocation,
            usableScreenFrame: target.screen.visibleFrame,
            recomputeSide: !wasClosing
        )
        let token = stateMachine.beginOpen()
        let motion = AccessibilitySupport.effectiveMotionStyle(for: configuration.appearance)

        if wingLayout != nil {
            startWidgetTelemetryIfNeeded()
        } else {
            telemetryService.stopMonitoring()
        }

        if !wasClosing {
            windowController.radialView.render(
                layout: layout,
                page: activePage,
                appearance: configuration.appearance,
                showTooltips: configuration.behavior.showTooltips,
                isAtRoot: navigator.isAtRoot,
                iconCache: iconCache,
                applicationService: applicationService,
                shortcutService: shortcutService,
                showShortcutDestinationsInTooltips: configuration.behavior.showShortcutDestinationsInTooltips,
                magneticSelection: configuration.behavior.magneticSelection,
                breadcrumbTitle: breadcrumbTitle(),
                widgets: configuration.widgets,
                wingLayout: wingLayout,
                telemetry: latestTelemetry
            )
            windowController.radialView.prepareForEntrance(motion: motion)
            windowController.presentPanel(
                layout: layout,
                screen: target.screen,
                anchorPoint: target.cursorLocation,
                positionMode: configuration.behavior.openingPosition,
                capturePreviousApp: true,
                wingLayout: wingLayout
            )
        }

        windowController.radialView.animateOpen(motion: motion) { [weak self] in
            self?.stateMachine.completeOpen(token: token)
        }
    }

    public func dismiss(reason: LauncherWindowController.DismissReason) {
        guard let token = stateMachine.beginClose() else { return }
        lastDismissReason = reason
        telemetryService.stopMonitoring()
        windowController.endLaunchHandoff()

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

    var isTelemetryMonitoringForTesting: Bool { telemetryService.isMonitoring }

    public func teardown() {
        telemetryService.stopMonitoring()
        stateMachine.forceHide()
        windowController.teardown()
    }

    // MARK: - Navigation & Item Activation

    private func handleItemActivated(_ item: OrbitalItem) {
        guard stateMachine.allowsItemActivation else { return }

        switch item.kind {
        case .application(let reference):
            launchApplication(reference)
        case .shortcut(let reference):
            launchShortcut(reference)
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

        let layout = computeLayout(for: page, visibleBounds: effectiveRingBounds(for: screenBounds))
        let wingLayout = buildWingLayout(
            for: layout,
            anchorPoint: CGPoint(x: windowController.panel.frame.midX, y: windowController.panel.frame.midY),
            usableScreenFrame: screenBounds,
            recomputeSide: false
        )
        windowController.updatePanelGeometryForFolderTransition(
            layout: layout,
            positionMode: configuration.behavior.openingPosition,
            wingLayout: wingLayout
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
            shortcutService: shortcutService,
            showShortcutDestinationsInTooltips: configuration.behavior.showShortcutDestinationsInTooltips,
            magneticSelection: configuration.behavior.magneticSelection,
            breadcrumbTitle: breadcrumbTitle(),
            widgets: configuration.widgets,
            wingLayout: wingLayout,
            telemetry: latestTelemetry
        ) { [weak self] in
            self?.stateMachine.completeFolderTransition(token: token)
        }
    }

    private func launchApplication(_ reference: ApplicationReference) {
        let resolution = applicationService.resolve(reference)
        guard resolution.isAvailable else {
            let pageContainingItem = navigator.currentPageID
            telemetryService.stopMonitoring()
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
        let staysOpen = configuration.behavior.keepOpenAfterLaunch
        if staysOpen {
            windowController.beginLaunchHandoff(to: Self.launchHandoffTarget(for: reference, resolvedURL: resolution.resolvedURL))
        }
        applicationService.launch(reference) { [weak self] result in
            if case .failure(let error) = result {
                if staysOpen { self?.dismiss(reason: .systemEvent) }
                self?.presentLaunchErrorAlert(error: error)
            }
        }
        finishOpeningItem(staysOpen: staysOpen)
    }

    /// Closes the launcher after an item was opened, or, with "Keep Orbital open after opening an item",
    /// leaves it on screen ready for the next item.
    private func finishOpeningItem(staysOpen: Bool) {
        guard staysOpen else {
            dismiss(reason: .launchedApplication)
            return
        }
        // Start the next search afresh (a search that just opened its best match would otherwise linger).
        if !windowController.radialView.searchQuery.isEmpty {
            windowController.radialView.updateSearch("")
        }
    }

    static func launchHandoffTarget(for reference: ApplicationReference, resolvedURL: URL?) -> LaunchHandoffTarget {
        let bundleIdentifier = reference.bundleIdentifier.flatMap { $0.isEmpty ? nil : $0 }
            ?? resolvedURL.flatMap { Bundle(url: $0)?.bundleIdentifier }
        return LaunchHandoffTarget(bundleIdentifier: bundleIdentifier, bundlePath: resolvedURL?.standardizedFileURL.path)
    }

    /// The app expected to open a shortcut's target: the app itself for an `.app` bundle, otherwise the default handler.
    private func launchHandoffTarget(forShortcutURL url: URL) -> LaunchHandoffTarget {
        if url.isFileURL {
            // Never let Launch Services inspect a file on a network share from the main thread.
            if shortcutService.isSlowPath(url.path) { return .unknown }
            if url.pathExtension.lowercased() == "app" {
                return LaunchHandoffTarget(bundleIdentifier: Bundle(url: url)?.bundleIdentifier, bundlePath: url.standardizedFileURL.path)
            }
        }
        guard let handler = NSWorkspace.shared.urlForApplication(toOpen: url) else { return .unknown }
        return LaunchHandoffTarget(bundleIdentifier: Bundle(url: handler)?.bundleIdentifier, bundlePath: handler.standardizedFileURL.path)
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

    private func launchShortcut(_ reference: ShortcutReference) {
        let resolution = shortcutService.resolve(reference)
        guard resolution.isAvailable else {
            let pageContainingItem = navigator.currentPageID
            telemetryService.stopMonitoring()
            stateMachine.forceHide()
            windowController.finishHidingPanel(reason: .systemEvent)
            if configuration.behavior.resetToRootOnDismiss {
                navigator.resetToRoot(rootID: configuration.root.id)
            }
            presentMissingShortcutAlert(reference: reference, resolution: resolution, pageID: pageContainingItem)
            return
        }

        windowController.clearSavedPreviousAppForLaunch()
        let staysOpen = configuration.behavior.keepOpenAfterLaunch
        if staysOpen, let url = resolution.resolvedURL {
            windowController.beginLaunchHandoff(to: launchHandoffTarget(forShortcutURL: url))
        }
        shortcutService.launch(reference) { [weak self] result in
            if case .failure(let error) = result {
                if staysOpen { self?.dismiss(reason: .systemEvent) }
                self?.presentShortcutLaunchErrorAlert(error: error)
            }
        }
        finishOpeningItem(staysOpen: staysOpen)
    }

    private func presentMissingShortcutAlert(reference: ShortcutReference, resolution: ShortcutResolution, pageID: UUID) {
        let reason: String
        if case .missing(let msg) = resolution {
            reason = msg
        } else {
            reason = "The shortcut target could not be found."
        }

        NSApp.activate()
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "“\(reference.name)” Could Not Be Found"
        alert.informativeText = "\(reason)\n\nIts entry in Orbital has been preserved so you can edit or remove it in Rings & Folders settings."
        alert.addButton(withTitle: "Open Settings…")
        alert.addButton(withTitle: "OK")
        if alert.runModal() == .alertFirstButtonReturn {
            onRequestOpenSettings?(pageID)
        }
    }

    private func presentShortcutLaunchErrorAlert(error: ShortcutLaunchError) {
        NSApp.activate()
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Could Not Open Shortcut"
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
        windowController.radialView.onWidgetAction = { [weak self] action in
            self?.handleWidgetAction(action)
        }
    }

    private func handleWidgetAction(_ action: WidgetAction) {
        switch action {
        case .toggleAudioMute:
            _ = telemetryService.toggleMute()
        case .setAudioVolume(let volume):
            _ = telemetryService.setOutputVolume(volume)
        case .openSystemSettings(let pane):
            if let url = URL(string: pane.urlString) {
                windowController.clearSavedPreviousAppForLaunch()
                NSWorkspace.shared.open(url)
                dismiss(reason: .launchedApplication)
            }
        case .openActivityMonitor:
            openSystemApplication(
                bundleIdentifier: "com.apple.ActivityMonitor",
                fallbackPath: "/System/Applications/Utilities/Activity Monitor.app"
            )
        case .openCalendar:
            openSystemApplication(bundleIdentifier: "com.apple.iCal", fallbackPath: "/System/Applications/Calendar.app")
        case .openOrbitalWidgetsSettings:
            dismiss(reason: .systemEvent)
            onRequestOpenWidgetsSettings?()
        }
    }

    /// Opens a bundled macOS app by bundle identifier (robust to relocation), falling back to its usual path.
    private func openSystemApplication(bundleIdentifier: String, fallbackPath: String) {
        let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleIdentifier)
            ?? URL(fileURLWithPath: fallbackPath)
        windowController.clearSavedPreviousAppForLaunch()
        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
        dismiss(reason: .launchedApplication)
    }

    /// Drops rebuildable caches (icons, widget symbols, rendered masks) in response to system memory pressure.
    /// Skipped while the launcher is on screen so nothing visible has to be re-rendered mid-animation.
    public func purgeCachesForMemoryPressure() {
        guard !stateMachine.isVisibleOrAnimating else { return }
        iconCache.clear()
        precomputedRootLayout = nil
        WidgetSymbolCache.removeAll()
        windowController.radialView.purgeRenderCaches()
    }

    private func startWidgetTelemetryIfNeeded() {
        guard configuration.widgets.isEffectivelyVisible else {
            telemetryService.stopMonitoring()
            return
        }
        let kinds = Set(configuration.widgets.items.map(\.kind))
        telemetryService.startMonitoring(for: kinds) { [weak self] snapshot in
            guard let self else { return }
            self.latestTelemetry = snapshot
            self.windowController.radialView.updateWidgetTelemetry(snapshot)
        }
    }

    private func effectiveRingBounds(for screenVisibleFrame: CGRect) -> CGRect {
        WidgetWingLayout.ringBounds(forScreenVisibleFrame: screenVisibleFrame, widgets: configuration.widgets)
    }

    private func buildWingLayout(
        for layout: PageLayoutResult,
        anchorPoint: CGPoint,
        usableScreenFrame: CGRect,
        recomputeSide: Bool
    ) -> WidgetWingLayout? {
        guard configuration.widgets.isEffectivelyVisible else { return nil }
        if recomputeSide {
            activeWingSide = WidgetWingLayout.resolveSide(
                placement: configuration.widgets.placement,
                anchorPoint: anchorPoint,
                ringLayout: layout,
                widgets: configuration.widgets,
                usableScreenFrame: usableScreenFrame
            )
        } else if configuration.widgets.placement != .auto {
            activeWingSide = (configuration.widgets.placement == .left) ? .left : .right
        }
        return WidgetWingLayout.compute(
            ringLayout: layout,
            widgets: configuration.widgets,
            side: activeWingSide
        )
    }

    private func warmUpForConfiguration() {
        iconCache.prewarm(page: configuration.root, maxItems: 48)
        if configuration.widgets.isEffectivelyVisible {
            // Slow first reads (disk capacity, CoreAudio start-up) happen off the main thread ahead of the first open.
            telemetryService.prewarm(for: Set(configuration.widgets.items.map(\.kind)))
        }
        if let screen = NSScreen.main ?? NSScreen.screens.first {
            let bounds = effectiveRingBounds(for: screen.visibleFrame)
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
        if page.id != configuration.root.id {
            // Folder pages may be sized relative to the main ring (Appearance ▸ Folder Size).
            let needsRoot = configuration.appearance.folderSizing == .matchMainRing
            return layoutEngine.layout(
                page: page,
                inRoot: configuration.root,
                appearance: configuration.appearance,
                availableBounds: visibleBounds,
                rootLayout: needsRoot ? computeLayout(for: configuration.root, visibleBounds: visibleBounds) : nil
            )
        }
        let result = layoutEngine.layout(
            page: page,
            appearance: configuration.appearance,
            availableBounds: visibleBounds
        )
        precomputedRootLayout = (visibleBounds, result)
        return result
    }

    private func refreshVisiblePageCoherently() {
        let page = navigator.currentPage(in: configuration.root)
        let bounds = windowController.panel.screen?.visibleFrame
            ?? NSScreen.main?.visibleFrame
            ?? CGRect(x: 0, y: 0, width: 1280, height: 800)
        let layout = computeLayout(for: page, visibleBounds: effectiveRingBounds(for: bounds))
        let wingLayout = buildWingLayout(
            for: layout,
            anchorPoint: CGPoint(x: windowController.panel.frame.midX, y: windowController.panel.frame.midY),
            usableScreenFrame: bounds,
            recomputeSide: false
        )
        if wingLayout != nil {
            startWidgetTelemetryIfNeeded()
        } else {
            telemetryService.stopMonitoring()
        }
        windowController.updatePanelGeometryForFolderTransition(
            layout: layout,
            positionMode: configuration.behavior.openingPosition,
            wingLayout: wingLayout
        )
        windowController.radialView.render(
            layout: layout,
            page: page,
            appearance: configuration.appearance,
            showTooltips: configuration.behavior.showTooltips,
            isAtRoot: navigator.isAtRoot,
            iconCache: iconCache,
            applicationService: applicationService,
            shortcutService: shortcutService,
            showShortcutDestinationsInTooltips: configuration.behavior.showShortcutDestinationsInTooltips,
            magneticSelection: configuration.behavior.magneticSelection,
            breadcrumbTitle: breadcrumbTitle(),
            widgets: configuration.widgets,
            wingLayout: wingLayout,
            telemetry: latestTelemetry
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

        case .shortcut(let reference):
            switch reference.targetKind {
            case .url:
                menu.addItem(ActionMenuItem(title: "Open Link", symbolName: "arrow.up.forward.app") { [weak self] in
                    self?.handleItemActivated(item)
                })
                menu.addItem(ActionMenuItem(title: "Copy URL", symbolName: "doc.on.doc") { [weak self] in
                    let pb = NSPasteboard.general
                    pb.clearContents()
                    pb.setString(reference.target, forType: .string)
                    self?.dismiss(reason: .escape)
                })
                menu.addItem(.separator())
                menu.addItem(ActionMenuItem(title: "Edit in Settings…", symbolName: "slider.horizontal.3") { [weak self] in
                    self?.dismiss(reason: .systemEvent)
                    self?.onRequestOpenSettings?(pageID)
                })

            case .filePath:
                let resolution = shortcutService.resolve(reference)
                guard let url = resolution.resolvedURL else {
                    menu.addItem(ActionMenuItem(title: "Repair “\(reference.name)” in Settings…", symbolName: "wrench.and.screwdriver") { [weak self] in
                        self?.dismiss(reason: .systemEvent)
                        self?.onRequestOpenSettings?(pageID)
                    })
                    return menu
                }
                menu.addItem(ActionMenuItem(title: "Open", symbolName: "arrow.up.forward.app") { [weak self] in
                    self?.handleItemActivated(item)
                })
                menu.addItem(ActionMenuItem(title: "Show in Finder", symbolName: "folder") { [weak self] in
                    self?.dismiss(reason: .launchedApplication)
                    NSWorkspace.shared.activateFileViewerSelecting([url])
                })
                menu.addItem(ActionMenuItem(title: "Copy Path", symbolName: "doc.on.doc") { [weak self] in
                    let pb = NSPasteboard.general
                    pb.clearContents()
                    pb.setString(url.path, forType: .string)
                    self?.dismiss(reason: .escape)
                })
                menu.addItem(.separator())
                menu.addItem(ActionMenuItem(title: "Edit in Settings…", symbolName: "slider.horizontal.3") { [weak self] in
                    self?.dismiss(reason: .systemEvent)
                    self?.onRequestOpenSettings?(pageID)
                })
            }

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
