import AppKit
import Combine
import Foundation
import UniformTypeIdentifiers

public enum SettingsSection: String, CaseIterable, Identifiable, Hashable, Sendable {
    case general
    case shortcut
    case ringsAndFolders
    case appearance
    case backup
    case about

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .general: return "General"
        case .shortcut: return "Shortcut"
        case .ringsAndFolders: return "Rings & Folders"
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
    public let iconCache: IconCache
    public let layoutEngine: RingLayoutEngine

    public var onConfigurationCommitted: ((OrbitalConfiguration) -> Void)?

    public init(
        loadReport: ConfigurationLoadReport,
        configStore: ConfigurationStore,
        hotkeyManager: HotkeyManager,
        loginItemService: LoginItemService,
        applicationService: ApplicationService,
        iconCache: IconCache,
        layoutEngine: RingLayoutEngine
    ) {
        self.loadReport = loadReport
        self.configuration = loadReport.configuration
        self.selectedPageID = loadReport.configuration.root.id
        self.configStore = configStore
        self.hotkeyManager = hotkeyManager
        self.loginItemService = loginItemService
        self.applicationService = applicationService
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

    @discardableResult
    public func mutateConfiguration(_ transform: (inout OrbitalConfiguration) throws -> Void) -> Bool {
        lastErrorMessage = nil
        var candidate = configuration
        do {
            try transform(&candidate)
            try ConfigurationValidator.validate(candidate)
            try configStore.save(candidate)
            configuration = candidate
            if FolderNavigator.findPage(id: selectedPageID, in: candidate.root) == nil {
                selectedPageID = candidate.root.id
            }
            onConfigurationCommitted?(candidate)
            return true
        } catch {
            lastErrorMessage = error.localizedDescription
            return false
        }
    }

    @discardableResult
    public func updateHotkey(_ newHotkey: HotkeyConfiguration) -> Bool {
        lastErrorMessage = nil
        statusMessage = nil

        switch hotkeyManager.register(newHotkey) {
        case .success(let registered):
            let saved = mutateConfiguration { cfg in
                cfg.hotkey = registered
            }
            if saved {
                statusMessage = "Shortcut updated to \(registered.displayString)."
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
        mutateConfiguration { cfg in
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
        mutateConfiguration { cfg in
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
        startAngle: Double?
    ) {
        mutateConfiguration { cfg in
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
        mutateConfiguration { cfg in
            FolderNavigator.updatePage(id: pageID, in: &cfg.root) { page in
                let dest = index + offset
                guard page.rings.indices.contains(index), page.rings.indices.contains(dest) else { return }
                let ring = page.rings.remove(at: index)
                page.rings.insert(ring, at: dest)
            }
        }
    }

    public func deleteRing(ringID: UUID, onPage pageID: UUID) {
        mutateConfiguration { cfg in
            FolderNavigator.updatePage(id: pageID, in: &cfg.root) { page in
                page.rings.removeAll { $0.id == ringID }
            }
        }
    }

    public func addApplication(_ app: DiscoveredApplication, toRing ringID: UUID, onPage pageID: UUID) {
        let item = OrbitalItem.application(
            name: app.name,
            bundleIdentifier: app.bundleIdentifier,
            path: app.path
        )
        mutateConfiguration { cfg in
            FolderNavigator.updatePage(id: pageID, in: &cfg.root) { page in
                if let idx = page.rings.firstIndex(where: { $0.id == ringID }) {
                    page.rings[idx].items.append(item)
                }
            }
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
        let ok = mutateConfiguration { cfg in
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
        mutateConfiguration { cfg in
            FolderNavigator.updatePage(id: pageID, in: &cfg.root) { page in
                page.name = trimmed
            }
        }
    }

    public func setFolderSymbol(pageID: UUID, symbolName: String?) {
        mutateConfiguration { cfg in
            FolderNavigator.updatePage(id: pageID, in: &cfg.root) { page in
                page.symbolName = symbolName
                page.customIconFilename = nil
            }
        }
        iconCache.clear()
    }

    public func importCustomFolderIcon(pageID: UUID, from url: URL) {
        lastErrorMessage = nil
        do {
            let filename = try configStore.importCustomIcon(from: url)
            let ok = mutateConfiguration { cfg in
                FolderNavigator.updatePage(id: pageID, in: &cfg.root) { page in
                    page.customIconFilename = filename
                }
            }
            if ok {
                iconCache.clear()
                statusMessage = "Updated custom folder icon."
            }
        } catch {
            lastErrorMessage = error.localizedDescription
        }
    }

    public func clearCustomFolderIcon(pageID: UUID) {
        mutateConfiguration { cfg in
            FolderNavigator.updatePage(id: pageID, in: &cfg.root) { page in
                page.customIconFilename = nil
            }
        }
        iconCache.clear()
    }

    public func deleteItem(itemID: UUID) {
        mutateConfiguration { cfg in
            _ = FolderNavigator.removeItem(id: itemID, in: &cfg.root)
        }
    }

    public func repairApplicationItem(itemID: UUID, with discovered: DiscoveredApplication) {
        mutateConfiguration { cfg in
            Self.replaceApplicationReference(itemID: itemID, reference: discovered.toReference(), in: &cfg.root)
        }
        iconCache.clear()
    }

    public func reorderItem(itemID: UUID, inRing ringID: UUID, onPage pageID: UUID, by offset: Int) {
        mutateConfiguration { cfg in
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
        mutateConfiguration { cfg in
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
        mutateConfiguration { cfg in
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
        do {
            try configStore.exportConfiguration(configuration, to: url)
            statusMessage = "Exported configuration to \(url.lastPathComponent)."
        } catch {
            lastErrorMessage = "Export failed: \(error.localizedDescription)"
        }
    }

    public func importConfiguration(from url: URL) -> Bool {
        lastErrorMessage = nil
        statusMessage = nil
        do {
            let imported = try configStore.importConfiguration(from: url)
            try configStore.save(imported)
            configuration = imported
            selectedPageID = imported.root.id
            iconCache.clear()
            _ = hotkeyManager.register(imported.hotkey)
            onConfigurationCommitted?(imported)
            statusMessage = "Imported configuration from \(url.lastPathComponent)."
            return true
        } catch {
            lastErrorMessage = "Import failed: \(error.localizedDescription)"
            return false
        }
    }

    public func resetToStarterConfiguration() {
        lastErrorMessage = nil
        statusMessage = nil
        let starter = ConfigurationStore.makeStarterConfiguration()
        do {
            try configStore.save(starter)
            configuration = starter
            selectedPageID = starter.root.id
            iconCache.clear()
            _ = hotkeyManager.register(starter.hotkey)
            onConfigurationCommitted?(starter)
            statusMessage = "Configuration reset to starter defaults."
        } catch {
            lastErrorMessage = "Reset failed: \(error.localizedDescription)"
        }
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
}
