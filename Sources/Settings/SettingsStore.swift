import AppKit
import Combine
import Foundation
import UniformTypeIdentifiers

public enum SettingsSection: String, CaseIterable, Identifiable, Hashable, Sendable {
    case general
    case shortcut
    case ringsAndFolders
    case widgets
    case appearance
    case backup
    case about

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .general: return "General"
        case .shortcut: return "Shortcut"
        case .ringsAndFolders: return "Rings & Folders"
        case .widgets: return "Widgets"
        case .appearance: return "Appearance"
        case .backup: return "Backup"
        case .about: return "About"
        }
    }

    public var symbolName: String {
        switch self {
        case .general: return "gearshape"
        case .shortcut: return "command"
        case .ringsAndFolders: return "circle.circle"
        case .widgets: return "square.grid.2x2"
        case .appearance: return "paintbrush"
        case .backup: return "externaldrive"
        case .about: return "info.circle"
        }
    }
}

/// Central observable state model bridging Settings views, ConfigurationStore, HotkeyManager,
/// LoginItemService, ApplicationService, IconCache, and LauncherController.
@MainActor
public final class OrbitalAppModel: ObservableObject {
    @Published public private(set) var configuration: OrbitalConfiguration
    @Published public var selectedSection: SettingsSection = .ringsAndFolders
    @Published public var selectedPageID: UUID
    @Published public private(set) var hotkeyStatus: HotkeyRegistrationStatus = .unregistered
    @Published public private(set) var loginItemState: LoginItemState = .disabled
    @Published public var lastErrorMessage: String?
    @Published public var statusMessage: String?

    public let loadReport: ConfigurationLoadReport
    public let configStore: ConfigurationStore
    public let hotkeyManager: HotkeyManager
    public let loginItemService: LoginItemService
    public let applicationService: ApplicationService
    public let shortcutService: ShortcutService
    public let iconCache: IconCache
    public let layoutEngine: RingLayoutEngine

    public var onConfigurationCommitted: ((OrbitalConfiguration) -> Void)?

    /// Delay before coalesced (slider-driven) edits are written to disk and pushed to the launcher.
    public static let coalescedCommitDelay: Duration = .milliseconds(350)
    /// True while coalesced edits are applied in memory but not yet saved.
    public private(set) var hasPendingChanges = false
    private var pendingCommitTask: Task<Void, Never>?
    /// Last configuration successfully written to disk (baseline for custom icon cleanup).
    private var persistedConfiguration: OrbitalConfiguration
    /// Custom icon files no longer referenced by a committed edit. They are deleted only when the editing
    /// session ends (Settings closes / app quits), so Undo can still bring a replaced or deleted icon back.
    private var pendingIconDeletions = Set<String>()

    /// Undo history for configuration edits in Settings (also used by text fields in the Settings window).
    public let undoManager = UndoManager()

    private var discoveredApplicationsCache: [DiscoveredApplication]?

    /// Separate small-icon cache for the application picker, so browsing hundreds of apps never evicts the
    /// launcher's prewarmed icons from the shared cache.
    public private(set) lazy var pickerIconCache = IconCache(
        applicationService: applicationService,
        configStore: configStore,
        shortcutService: shortcutService,
        maxItemCount: 400,
        maxCostBytes: 8 * 1024 * 1024,
        renderPointSize: 32
    )

    public init(
        loadReport: ConfigurationLoadReport,
        configStore: ConfigurationStore,
        hotkeyManager: HotkeyManager,
        loginItemService: LoginItemService,
        applicationService: ApplicationService,
        shortcutService: ShortcutService = ShortcutService(),
        iconCache: IconCache,
        layoutEngine: RingLayoutEngine
    ) {
        self.loadReport = loadReport
        self.configuration = loadReport.configuration
        self.persistedConfiguration = loadReport.configuration
        self.selectedPageID = loadReport.configuration.root.id
        self.configStore = configStore
        self.hotkeyManager = hotkeyManager
        self.loginItemService = loginItemService
        self.applicationService = applicationService
        self.shortcutService = shortcutService
        self.iconCache = iconCache
        self.layoutEngine = layoutEngine
        self.hotkeyStatus = hotkeyManager.status
        self.loginItemState = loginItemService.currentState()

        hotkeyManager.onStatusChanged = { [weak self] newStatus in
            self?.hotkeyStatus = newStatus
        }
    }

    public var currentSelectedPage: OrbitalPage {
        FolderNavigator.findPage(id: selectedPageID, in: configuration.root) ?? configuration.root
    }

    public var flattenedPages: [(page: OrbitalPage, depth: Int)] {
        FolderNavigator.flattenPages(in: configuration.root)
    }

    public func refreshLoginItemState() {
        loginItemState = loginItemService.currentState()
    }

    public func setLaunchAtLogin(_ enabled: Bool) {
        lastErrorMessage = nil
        switch loginItemService.setEnabled(enabled) {
        case .success(let state):
            loginItemState = state
        case .failure(let error):
            loginItemState = loginItemService.currentState()
            lastErrorMessage = "Could not update Launch at Login: \(error.localizedDescription)"
        }
    }

    // MARK: - Validated Configuration Mutations

    /// Validates and applies a configuration edit.
    ///
    /// - Parameter coalescing: Pass `true` for continuous input such as slider drags. The edit is applied in
    ///   memory immediately (so the live preview updates), but the disk write and launcher refresh are deferred
    ///   until input pauses for `coalescedCommitDelay`, instead of happening on every slider tick.
    ///   A continuous burst of coalesced edits registers a single undo step.
    /// - Parameter actionName: Shown in Edit ▸ Undo / Redo (e.g. "Undo Delete Ring").
    @discardableResult
    public func mutateConfiguration(
        actionName: String? = nil,
        coalescing: Bool = false,
        _ transform: (inout OrbitalConfiguration) throws -> Void
    ) -> Bool {
        lastErrorMessage = nil
        let previous = configuration
        var candidate = configuration
        do {
            try transform(&candidate)
            try ConfigurationValidator.validate(candidate)
        } catch {
            lastErrorMessage = error.localizedDescription
            return false
        }
        guard candidate != previous else { return true }

        if coalescing {
            if !hasPendingChanges {
                registerUndo(restoring: previous, actionName: actionName)
            }
            applyInMemory(candidate)
            hasPendingChanges = true
            schedulePendingCommit()
            return true
        }
        guard commit(candidate) else { return false }
        registerUndo(restoring: previous, actionName: actionName)
        return true
    }

    /// Immediately saves any coalesced edits (e.g. when Settings closes or the app quits).
    public func flushPendingChanges() {
        guard hasPendingChanges else { return }
        _ = commit(configuration)
    }

    /// Ends a Settings editing session: saves pending edits, deletes custom icon files that are no longer
    /// referenced, and clears the undo history (which could otherwise point at those deleted files).
    public func finalizeEditingSession() {
        flushPendingChanges()
        let deletable = pendingIconDeletions.subtracting(configuration.root.referencedCustomIconFilenames)
        if !deletable.isEmpty {
            configStore.removeCustomIcons(named: deletable)
        }
        pendingIconDeletions.removeAll()
        undoManager.removeAllActions()
        // The picker's small icons are only needed while Settings is open; they are re-rendered on demand.
        pickerIconCache.clear()
    }

    /// Drops rebuildable Settings-side caches when macOS reports memory pressure.
    public func purgeCachesForMemoryPressure() {
        pickerIconCache.clear()
        discoveredApplicationsCache = nil
    }

    // MARK: - Undo / Redo

    private func registerUndo(restoring snapshot: OrbitalConfiguration, actionName: String?) {
        // With event-based grouping (the normal UI case) AppKit groups per event; tests and other callers that
        // disable it get one explicit group per edit.
        let needsExplicitGroup = !undoManager.groupsByEvent
        if needsExplicitGroup { undoManager.beginUndoGrouping() }
        undoManager.registerUndo(withTarget: self) { model in
            MainActor.assumeIsolated {
                model.restoreSnapshot(snapshot, actionName: actionName)
            }
        }
        if let actionName {
            undoManager.setActionName(actionName)
        }
        if needsExplicitGroup { undoManager.endUndoGrouping() }
    }

    /// Applies an undo/redo snapshot and registers the inverse step.
    private func restoreSnapshot(_ snapshot: OrbitalConfiguration, actionName: String?) {
        let current = configuration
        var target = snapshot
        if target.hotkey != current.hotkey {
            // Keep the saved shortcut identical to the one that is actually registered.
            if case .failure = hotkeyManager.register(target.hotkey) {
                target.hotkey = hotkeyManager.currentHotkey ?? current.hotkey
            }
        }
        registerUndo(restoring: current, actionName: actionName)
        _ = commit(target)
    }

    private func commit(_ candidate: OrbitalConfiguration) -> Bool {
        let hadPendingChanges = hasPendingChanges
        cancelPendingCommit()
        do {
            try configStore.save(candidate)
        } catch {
            lastErrorMessage = error.localizedDescription
            if hadPendingChanges {
                // Earlier coalesced edits are still only in memory; retry them on the next flush.
                hasPendingChanges = true
            }
            return false
        }

        // Remember custom icon files this edit stopped referencing (replaced, cleared, or deleted folders);
        // `finalizeEditingSession` deletes the ones that are still unreferenced.
        pendingIconDeletions.formUnion(
            persistedConfiguration.root.referencedCustomIconFilenames
                .subtracting(candidate.root.referencedCustomIconFilenames)
        )
        persistedConfiguration = candidate
        applyInMemory(candidate)
        onConfigurationCommitted?(candidate)
        return true
    }

    private func applyInMemory(_ candidate: OrbitalConfiguration) {
        configuration = candidate
        if FolderNavigator.findPage(id: selectedPageID, in: candidate.root) == nil {
            selectedPageID = candidate.root.id
        }
    }

    private func schedulePendingCommit() {
        pendingCommitTask?.cancel()
        pendingCommitTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: OrbitalAppModel.coalescedCommitDelay)
            guard !Task.isCancelled else { return }
            self?.flushPendingChanges()
        }
    }

    private func cancelPendingCommit() {
        pendingCommitTask?.cancel()
        pendingCommitTask = nil
        hasPendingChanges = false
    }

    @discardableResult
    public func updateHotkey(_ newHotkey: HotkeyConfiguration) -> Bool {
        lastErrorMessage = nil
        statusMessage = nil

        let previousHotkey = hotkeyManager.currentHotkey
        switch hotkeyManager.register(newHotkey) {
        case .success(let registered):
            let saved = mutateConfiguration(actionName: "Change Shortcut") { cfg in
                cfg.hotkey = registered
            }
            if saved {
                statusMessage = "Shortcut updated to \(registered.displayString)."
            } else if let previousHotkey, previousHotkey != registered {
                // Keep the active shortcut identical to the saved one.
                let saveError = lastErrorMessage
                _ = hotkeyManager.register(previousHotkey)
                lastErrorMessage = saveError
            }
            return saved
        case .failure(let error):
            hotkeyStatus = hotkeyManager.status
            lastErrorMessage = error.localizedDescription
            return false
        }
    }

    public func restoreDefaultHotkey() {
        _ = updateHotkey(.defaultHotkey)
    }

    public func suspendHotkeyForRecording() {
        hotkeyManager.suspendForRecording()
    }

    public func resumeHotkeyAfterRecording() {
        hotkeyManager.resumeAfterRecording()
    }

    // MARK: - Ring & Folder Editing

    public func addRing(toPage pageID: UUID) {
        mutateConfiguration(actionName: "Add Ring") { cfg in
            FolderNavigator.updatePage(id: pageID, in: &cfg.root) { page in
                let nextNumber = page.rings.count + 1
                let name = nextNumber == 1 ? "Inner Ring" : "Ring \(nextNumber)"
                page.rings.append(OrbitalRing(name: name))
            }
        }
    }

    public func renameRing(ringID: UUID, onPage pageID: UUID, to newName: String) {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            lastErrorMessage = "Ring name cannot be empty."
            return
        }
        mutateConfiguration(actionName: "Rename Ring") { cfg in
            FolderNavigator.updatePage(id: pageID, in: &cfg.root) { page in
                if let idx = page.rings.firstIndex(where: { $0.id == ringID }) {
                    page.rings[idx].name = trimmed
                }
            }
        }
    }

    public func updateRingOverrides(
        ringID: UUID,
        onPage pageID: UUID,
        iconSize: Double?,
        radius: Double?,
        spacing: Double?,
        startAngle: Double?,
        coalescing: Bool = false
    ) {
        mutateConfiguration(actionName: "Change Ring Geometry", coalescing: coalescing) { cfg in
            FolderNavigator.updatePage(id: pageID, in: &cfg.root) { page in
                if let idx = page.rings.firstIndex(where: { $0.id == ringID }) {
                    page.rings[idx].iconSizeOverride = iconSize
                    page.rings[idx].radiusOverride = radius
                    page.rings[idx].minimumItemSpacingOverride = spacing
                    page.rings[idx].startingAngleDegreesOverride = startAngle
                }
            }
        }
    }

    public func moveRing(onPage pageID: UUID, from index: Int, by offset: Int) {
        mutateConfiguration(actionName: "Move Ring") { cfg in
            FolderNavigator.updatePage(id: pageID, in: &cfg.root) { page in
                let dest = index + offset
                guard page.rings.indices.contains(index), page.rings.indices.contains(dest) else { return }
                let ring = page.rings.remove(at: index)
                page.rings.insert(ring, at: dest)
            }
        }
    }

    public func deleteRing(ringID: UUID, onPage pageID: UUID) {
        mutateConfiguration(actionName: "Delete Ring") { cfg in
            FolderNavigator.updatePage(id: pageID, in: &cfg.root) { page in
                page.rings.removeAll { $0.id == ringID }
            }
        }
    }

    public func addApplication(_ app: DiscoveredApplication, toRing ringID: UUID, onPage pageID: UUID) {
        addApplications([app], toRing: ringID, onPage: pageID)
    }

    /// Adds several applications to a ring as one edit (one undo step).
    public func addApplications(_ apps: [DiscoveredApplication], toRing ringID: UUID, onPage pageID: UUID) {
        guard !apps.isEmpty else { return }
        let items = apps.map {
            OrbitalItem.application(name: $0.name, bundleIdentifier: $0.bundleIdentifier, path: $0.path)
        }
        mutateConfiguration(actionName: apps.count == 1 ? "Add Application" : "Add Applications") { cfg in
            FolderNavigator.updatePage(id: pageID, in: &cfg.root) { page in
                if let idx = page.rings.firstIndex(where: { $0.id == ringID }) {
                    page.rings[idx].items.append(contentsOf: items)
                }
            }
        }
    }

    /// Standardized paths of applications already on a page (any ring), for "Added" badges in the picker.
    public func applicationPaths(onPage pageID: UUID) -> Set<String> {
        guard let page = FolderNavigator.findPage(id: pageID, in: configuration.root) else { return [] }
        var paths = Set<String>()
        for ring in page.rings {
            for item in ring.items {
                if let reference = item.applicationReference {
                    paths.insert(URL(fileURLWithPath: reference.path).standardizedFileURL.path)
                }
            }
        }
        return paths
    }

    /// Installed applications, scanned once and then reused until a refresh is requested.
    public func discoveredApplications(refresh: Bool = false) async -> [DiscoveredApplication] {
        if !refresh, let cached = discoveredApplicationsCache {
            return cached
        }
        let apps = await applicationService.discoverApplications()
        discoveredApplicationsCache = apps
        return apps
    }

    public func applyLayoutPreset(_ preset: LayoutPreset) {
        mutateConfiguration(actionName: "Apply \(preset.displayName) Layout") { cfg in
            preset.apply(to: &cfg.appearance)
        }
    }

    // MARK: - Side Widgets Editing

    public func setWidgetsEnabled(_ enabled: Bool) {
        mutateConfiguration(actionName: enabled ? "Enable Side Widgets" : "Disable Side Widgets") { cfg in
            cfg.widgets.enabled = enabled
            if enabled && cfg.widgets.items.isEmpty {
                cfg.widgets.items = WidgetConfiguration.starterItems
            }
        }
    }

    public func addWidget(_ kind: WidgetKind) {
        guard configuration.widgets.items.count < WidgetConfiguration.maxWidgetCount else {
            lastErrorMessage = "You can show at most \(WidgetConfiguration.maxWidgetCount) side widgets at once."
            return
        }
        mutateConfiguration(actionName: "Add \(kind.displayName) Widget") { cfg in
            cfg.widgets.items.append(WidgetItem(kind: kind))
        }
    }

    public func removeWidget(id: UUID) {
        mutateConfiguration(actionName: "Remove Widget") { cfg in
            cfg.widgets.items.removeAll { $0.id == id }
        }
    }

    public func moveWidget(id: UUID, by offset: Int) {
        mutateConfiguration(actionName: "Reorder Widget") { cfg in
            guard let index = cfg.widgets.items.firstIndex(where: { $0.id == id }) else { return }
            let dest = index + offset
            guard cfg.widgets.items.indices.contains(dest) else { return }
            let item = cfg.widgets.items.remove(at: index)
            cfg.widgets.items.insert(item, at: dest)
        }
    }

    /// Restores the starter widget list only; placement, style, width and the on/off switch are kept.
    public func resetWidgetsToStarterSet() {
        mutateConfiguration(actionName: "Restore Default Widgets") { cfg in
            cfg.widgets.items = WidgetConfiguration.starterItems
        }
    }

    @discardableResult
    public func addFolder(named rawName: String, symbolName: String? = "folder.fill", toRing ringID: UUID, onPage pageID: UUID) -> UUID? {
        let trimmed = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            lastErrorMessage = "Folder name cannot be empty."
            return nil
        }

        let newFolderPage = OrbitalPage(
            name: trimmed,
            rings: [OrbitalRing(name: "Inner Ring")],
            symbolName: symbolName
        )
        let folderItem = OrbitalItem.folder(page: newFolderPage)
        let ok = mutateConfiguration(actionName: "New Folder") { cfg in
            FolderNavigator.updatePage(id: pageID, in: &cfg.root) { page in
                if let idx = page.rings.firstIndex(where: { $0.id == ringID }) {
                    page.rings[idx].items.append(folderItem)
                }
            }
        }
        return ok ? newFolderPage.id : nil
    }

    public func renamePage(pageID: UUID, to newName: String) {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            lastErrorMessage = "Folder name cannot be empty."
            return
        }
        mutateConfiguration(actionName: "Rename Folder") { cfg in
            FolderNavigator.updatePage(id: pageID, in: &cfg.root) { page in
                page.name = trimmed
            }
        }
    }

    // Folder icon cache keys include the symbol name and custom icon filename (new imports get a new
    // filename), so these edits never need to clear — and thereby cold-start — the shared icon cache.

    public func setFolderSymbol(pageID: UUID, symbolName: String?) {
        mutateConfiguration(actionName: "Change Folder Icon") { cfg in
            FolderNavigator.updatePage(id: pageID, in: &cfg.root) { page in
                page.symbolName = symbolName
                page.customIconFilename = nil
            }
        }
    }

    public func importCustomFolderIcon(pageID: UUID, from url: URL) {
        lastErrorMessage = nil
        do {
            let filename = try configStore.importCustomIcon(from: url)
            let ok = mutateConfiguration(actionName: "Change Folder Icon") { cfg in
                FolderNavigator.updatePage(id: pageID, in: &cfg.root) { page in
                    page.customIconFilename = filename
                }
            }
            if ok {
                statusMessage = "Updated custom folder icon."
            } else {
                // Don't leave the freshly imported file behind if the configuration change was rejected.
                configStore.removeCustomIcons(named: [filename])
            }
        } catch {
            lastErrorMessage = error.localizedDescription
        }
    }

    public func clearCustomFolderIcon(pageID: UUID) {
        mutateConfiguration(actionName: "Clear Folder Icon") { cfg in
            FolderNavigator.updatePage(id: pageID, in: &cfg.root) { page in
                page.customIconFilename = nil
            }
        }
    }

    public func deleteItem(itemID: UUID) {
        mutateConfiguration(actionName: "Remove from Orbital") { cfg in
            _ = FolderNavigator.removeItem(id: itemID, in: &cfg.root)
        }
    }

    public func repairApplicationItem(itemID: UUID, with discovered: DiscoveredApplication) {
        // Application icons are cached by resolved bundle path, so the repaired reference gets its own entry.
        mutateConfiguration(actionName: "Repair Application") { cfg in
            Self.replaceApplicationReference(itemID: itemID, reference: discovered.toReference(), in: &cfg.root)
        }
    }

    // MARK: - Shortcut Editing

    @discardableResult
    public func addShortcut(
        _ reference: ShortcutReference,
        toRing ringID: UUID,
        onPage pageID: UUID
    ) -> UUID? {
        guard let normalized = normalizedShortcutReference(reference) else { return nil }
        let item = OrbitalItem.shortcut(normalized)
        var didInsert = false
        let ok = mutateConfiguration(actionName: "Add Shortcut") { cfg in
            _ = FolderNavigator.updatePage(id: pageID, in: &cfg.root) { page in
                if let idx = page.rings.firstIndex(where: { $0.id == ringID }) {
                    page.rings[idx].items.append(item)
                    didInsert = true
                }
            }
        }
        guard ok else { return nil }
        guard didInsert else {
            // Without this the caller would be told the shortcut was added when nothing changed.
            lastErrorMessage = "The ring for this shortcut no longer exists."
            return nil
        }
        return item.id
    }

    @discardableResult
    public func updateShortcut(itemID: UUID, with reference: ShortcutReference) -> Bool {
        guard let normalized = normalizedShortcutReference(reference) else { return false }
        var didFind = false
        let ok = mutateConfiguration(actionName: "Edit Shortcut") { cfg in
            didFind = Self.updateShortcutReference(itemID: itemID, in: &cfg.root) { current in
                current = normalized
            }
        }
        guard ok else { return false }
        guard didFind else {
            lastErrorMessage = "This shortcut no longer exists."
            return false
        }
        return true
    }

    public func repairShortcutFilePath(itemID: UUID, newPath: String) {
        let expanded = ShortcutService.expandTildePath(newPath)
        guard ConfigurationValidator.isValidShortcutFilePath(expanded) else {
            lastErrorMessage = "Enter a valid absolute file path."
            return
        }
        mutateConfiguration(actionName: "Repair Shortcut") { cfg in
            _ = Self.updateShortcutReference(itemID: itemID, in: &cfg.root) { ref in
                ref.targetKind = .filePath
                ref.target = expanded
            }
        }
    }

    /// Imports an image file into `<configDir>/icons/` for a shortcut (cleaned up if the sheet is cancelled).
    public func importCustomShortcutIcon(from url: URL) throws -> String {
        try configStore.importCustomIcon(from: url, prefix: "shortcut")
    }

    /// Manually fetches a website's favicon and stores it locally as a normalized 256×256 PNG.
    /// Invoked strictly on explicit user action in Settings.
    public func fetchAndImportSiteIcon(for rawURL: String) async throws -> String {
        guard let normalized = ShortcutService.normalizeURLString(rawURL),
              let url = URL(string: normalized) else {
            throw FaviconFetchError.unsupportedURL
        }
        let iconData = try await FaviconFetcher.fetchBestIconData(for: url)
        return try configStore.importCustomIconData(iconData, prefix: "shortcut")
    }

    /// Deletes temporary icon files created inside an uncommitted Shortcut Editor sheet without touching any
    /// icon currently referenced by the configuration or persisted baseline.
    public func discardUnreferencedTemporaryIcons(_ filenames: Set<String>) {
        guard !filenames.isEmpty else { return }
        let protected = configuration.root.referencedCustomIconFilenames
            .union(persistedConfiguration.root.referencedCustomIconFilenames)
            .union(pendingIconDeletions)
        let deletable = filenames.subtracting(protected)
        if !deletable.isEmpty {
            configStore.removeCustomIcons(named: deletable)
        }
    }

    private func normalizedShortcutReference(_ reference: ShortcutReference) -> ShortcutReference? {
        let trimmedName = reference.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else {
            lastErrorMessage = "Shortcut name cannot be empty."
            return nil
        }

        let normalizedTarget: String
        switch reference.targetKind {
        case .url:
            guard let cleanURL = ShortcutService.normalizeURLString(reference.target) else {
                lastErrorMessage = ShortcutService.validationMessage(forTarget: reference.target, kind: .url)
                    ?? "Enter a valid URL."
                return nil
            }
            normalizedTarget = cleanURL
        case .filePath:
            let expanded = ShortcutService.expandTildePath(reference.target)
            guard ConfigurationValidator.isValidShortcutFilePath(expanded) else {
                lastErrorMessage = ShortcutService.validationMessage(forTarget: reference.target, kind: .filePath)
                    ?? "Enter a valid absolute file path."
                return nil
            }
            normalizedTarget = expanded
        }

        var updated = reference
        updated.name = trimmedName
        updated.target = normalizedTarget
        return updated
    }

    public func reorderItem(itemID: UUID, inRing ringID: UUID, onPage pageID: UUID, by offset: Int) {
        mutateConfiguration(actionName: "Reorder Item") { cfg in
            FolderNavigator.updatePage(id: pageID, in: &cfg.root) { page in
                guard let rIdx = page.rings.firstIndex(where: { $0.id == ringID }),
                      let iIdx = page.rings[rIdx].items.firstIndex(where: { $0.id == itemID }) else { return }
                let dest = iIdx + offset
                guard page.rings[rIdx].items.indices.contains(dest) else { return }
                let item = page.rings[rIdx].items.remove(at: iIdx)
                page.rings[rIdx].items.insert(item, at: dest)
            }
        }
    }

    public func moveItem(itemID: UUID, toPage targetPageID: UUID, ringID targetRingID: UUID, at index: Int? = nil) {
        mutateConfiguration(actionName: "Move Item") { cfg in
            try FolderNavigator.moveItem(
                itemID: itemID,
                toPage: targetPageID,
                ringID: targetRingID,
                at: index,
                in: &cfg.root
            )
        }
    }

    /// Moves an item into a target folder page's first ring (creating an Inner Ring if the folder has none).
    public func moveItem(itemID: UUID, intoFolderPage targetPageID: UUID) {
        mutateConfiguration(actionName: "Move Item") { cfg in
            guard var targetPage = FolderNavigator.findPage(id: targetPageID, in: cfg.root) else {
                throw HierarchyMutationError.pageNotFound(targetPageID)
            }
            let targetRingID: UUID
            if let first = targetPage.rings.first {
                targetRingID = first.id
            } else {
                let newRing = OrbitalRing(name: "Inner Ring")
                targetPage.rings.append(newRing)
                FolderNavigator.updatePage(id: targetPageID, in: &cfg.root) { page in
                    page.rings.append(newRing)
                }
                targetRingID = newRing.id
            }
            try FolderNavigator.moveItem(
                itemID: itemID,
                toPage: targetPageID,
                ringID: targetRingID,
                at: nil,
                in: &cfg.root
            )
        }
    }

    // MARK: - Backup / Import / Export / Reset

    public func exportConfiguration(to url: URL) {
        lastErrorMessage = nil
        statusMessage = nil
        flushPendingChanges()
        do {
            let summary = try configStore.exportConfiguration(configuration, to: url)
            var message = "Exported configuration to \(url.lastPathComponent)"
            if summary.includedIconCount > 0 {
                let size = ByteCountFormatter.string(fromByteCount: Int64(summary.byteCount), countStyle: .file)
                message += " with \(summary.includedIconCount) custom icon\(summary.includedIconCount == 1 ? "" : "s") (\(size))"
            }
            statusMessage = message + "."
            if !summary.missingIconFilenames.isEmpty {
                let count = summary.missingIconFilenames.count
                lastErrorMessage = "\(count) custom icon file\(count == 1 ? " was" : "s were") missing and \(count == 1 ? "is" : "are") not in the backup; those items will use their default icon when restored."
            }
        } catch {
            lastErrorMessage = "Export failed: \(error.localizedDescription)"
        }
    }

    @discardableResult
    public func importConfiguration(from url: URL) -> Bool {
        lastErrorMessage = nil
        statusMessage = nil
        do {
            let result = try configStore.importConfigurationWithReport(from: url)
            // Importing is an explicit choice to replace a configuration kept for a newer Orbital (a copy is kept).
            try configStore.releaseNewerConfigurationProtection()
            let hotkeyProblem = try replaceConfiguration(with: result.configuration, actionName: "Import Configuration")
            var message = "Imported configuration from \(url.lastPathComponent)."
            if !result.repairNotes.isEmpty {
                let count = result.repairNotes.count
                message += " Fixed \(count) invalid setting\(count == 1 ? "" : "s")."
            }
            statusMessage = message
            if let hotkeyProblem {
                lastErrorMessage = "Imported, but its shortcut could not be used: \(hotkeyProblem)"
            }
            return true
        } catch {
            lastErrorMessage = "Import failed: \(error.localizedDescription)"
            return false
        }
    }

    public func resetToStarterConfiguration() {
        lastErrorMessage = nil
        statusMessage = nil
        do {
            // Resetting is an explicit choice to replace a configuration kept for a newer Orbital (a copy is kept).
            try configStore.releaseNewerConfigurationProtection()
            let hotkeyProblem = try replaceConfiguration(with: ConfigurationStore.makeStarterConfiguration(), actionName: "Reset Configuration")
            statusMessage = "Configuration reset to starter defaults."
            if let hotkeyProblem {
                lastErrorMessage = "Reset, but the default shortcut could not be used: \(hotkeyProblem)"
            }
        } catch {
            lastErrorMessage = "Reset failed: \(error.localizedDescription)"
        }
    }

    /// Replaces the whole configuration (import / reset) while keeping the saved shortcut identical to the
    /// shortcut that is actually registered. If the new shortcut cannot be registered, `HotkeyManager` keeps the
    /// previous one active, and that previous shortcut is what gets saved.
    ///
    /// - Returns: A description of the shortcut problem, or `nil` if the new shortcut is active.
    private func replaceConfiguration(with newConfiguration: OrbitalConfiguration, actionName: String) throws -> String? {
        let previous = configuration
        cancelPendingCommit()
        var candidate = newConfiguration
        let previousHotkey = hotkeyManager.currentHotkey
        var hotkeyProblem: String?
        if case .failure(let error) = hotkeyManager.register(candidate.hotkey) {
            hotkeyProblem = error.localizedDescription
            if let active = hotkeyManager.currentHotkey {
                candidate.hotkey = active
            }
        }

        do {
            try configStore.save(candidate)
        } catch {
            if let previousHotkey, previousHotkey != hotkeyManager.currentHotkey {
                _ = hotkeyManager.register(previousHotkey)
            }
            throw error
        }

        // Whole-configuration replacement intentionally does not delete custom icon files, so older backups
        // that reference icons by filename can still be restored afterwards.
        persistedConfiguration = candidate
        configuration = candidate
        selectedPageID = candidate.root.id
        iconCache.clear()
        onConfigurationCommitted?(candidate)
        registerUndo(restoring: previous, actionName: actionName)
        return hotkeyProblem
    }

    private static func replaceApplicationReference(itemID: UUID, reference: ApplicationReference, in page: inout OrbitalPage) {
        for rIdx in page.rings.indices {
            for iIdx in page.rings[rIdx].items.indices {
                if page.rings[rIdx].items[iIdx].id == itemID {
                    page.rings[rIdx].items[iIdx].kind = .application(reference)
                    return
                }
                if case .folder(var child) = page.rings[rIdx].items[iIdx].kind {
                    replaceApplicationReference(itemID: itemID, reference: reference, in: &child)
                    page.rings[rIdx].items[iIdx].kind = .folder(child)
                }
            }
        }
    }

    /// Applies `transform` to the shortcut with `itemID` anywhere in the tree; returns whether it was found.
    @discardableResult
    private static func updateShortcutReference(itemID: UUID, in page: inout OrbitalPage, transform: (inout ShortcutReference) -> Void) -> Bool {
        for rIdx in page.rings.indices {
            for iIdx in page.rings[rIdx].items.indices {
                if page.rings[rIdx].items[iIdx].id == itemID,
                   case .shortcut(var existing) = page.rings[rIdx].items[iIdx].kind {
                    transform(&existing)
                    page.rings[rIdx].items[iIdx].kind = .shortcut(existing)
                    return true
                }
                if case .folder(var child) = page.rings[rIdx].items[iIdx].kind,
                   updateShortcutReference(itemID: itemID, in: &child, transform: transform) {
                    page.rings[rIdx].items[iIdx].kind = .folder(child)
                    return true
                }
            }
        }
        return false
    }
}
