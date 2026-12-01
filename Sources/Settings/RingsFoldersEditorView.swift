import AppKit
import SwiftUI
import UniformTypeIdentifiers

@MainActor
private final class RingsFoldersEditorState: ObservableObject {
    @Published var appPickerTargetRingID: UUID?
    @Published var shortcutSheetMode: ShortcutEditorSheetMode?
    @Published var newFolderTargetRingID: UUID?
    @Published var newFolderName = ""
    @Published var newFolderSymbol = "folder.fill"
    @Published var showFolderIconPopover = false
    @Published var iconSearchQuery = ""
    @Published var renamingRingID: UUID?
    @Published var renamingRingText = ""
    @Published var editingPageName = ""
    @Published var expandedRingSettings: Set<UUID> = []
    @Published var pendingDeleteItem: OrbitalItem?
    @Published var pendingDeleteRing: OrbitalRing?

    // MARK: Live drag reordering

    /// Item currently being dragged from this editor.
    @Published var draggingItemID: UUID?
    /// Ring order shown while dragging (rows slide apart to open a gap); `nil` means the saved order.
    @Published var previewRings: [OrbitalRing]?
    /// Sidebar page currently under a drag, for highlighting.
    @Published var targetedFolderID: UUID?

    private var dragEndTimer: Timer?
    private var releasedTicks = 0

    func beginDrag(_ itemID: UUID) {
        draggingItemID = itemID
        previewRings = nil
        watchForCancelledDrag()
    }

    /// Ends the drag; any preview order is dropped (animating back to the saved order if not committed).
    func endDrag() {
        draggingItemID = nil
        previewRings = nil
        targetedFolderID = nil
        dragEndTimer?.invalidate()
        dragEndTimer = nil
    }

    /// SwiftUI has no callback for a drag released outside every drop target, so while a drag is active this
    /// checks whether the mouse button is up. A successful drop ends the drag first, within the same mouse-up;
    /// otherwise, after two quiet ticks (matching the system's snap-back of the drag image), the preview reverts.
    private func watchForCancelledDrag() {
        dragEndTimer?.invalidate()
        releasedTicks = 0
        let timer = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                guard self.draggingItemID != nil else {
                    self.dragEndTimer?.invalidate()
                    self.dragEndTimer = nil
                    return
                }
                if NSEvent.pressedMouseButtons & 1 == 0 {
                    self.releasedTicks += 1
                    if self.releasedTicks >= 2 {
                        self.endDrag()
                    }
                } else {
                    self.releasedTicks = 0
                }
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        dragEndTimer = timer
    }
}

/// Routes drop events to closures so rows and ring cards can drive the live reorder preview.
private struct ReorderDropDelegate: DropDelegate {
    let onEnter: @MainActor () -> Void
    let onPerform: @MainActor (DropInfo) -> Bool

    func validateDrop(info: DropInfo) -> Bool {
        info.hasItemsConforming(to: [.plainText])
    }

    func dropEntered(info: DropInfo) {
        onEnter()
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: .move)
    }

    func performDrop(info: DropInfo) -> Bool {
        onPerform(info)
    }
}

/// Full native editor for concentric rings, virtual folders, drag-and-drop item movement,
/// missing-app repair, custom folder icons, destructive-deletion confirmation, and live preview.
public struct RingsFoldersEditorView: View {
    @ObservedObject var model: OrbitalAppModel
    @StateObject private var viewState = RingsFoldersEditorState()
    @Namespace private var rowNamespace
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(model: OrbitalAppModel) {
        self.model = model
    }

    private var selectedPage: OrbitalPage {
        model.currentSelectedPage
    }

    /// Rings as shown: the live drag preview while dragging, otherwise the saved order.
    private var displayedRings: [OrbitalRing] {
        viewState.previewRings ?? selectedPage.rings
    }

    /// Changes whenever rings or items are reordered (drag preview, arrow buttons, Move to, Undo),
    /// driving one shared reorder animation.
    private var orderSignature: [[UUID]] {
        displayedRings.map { [$0.id] + $0.items.map(\.id) }
    }

    private var reorderAnimation: Animation {
        reduceMotion ? .easeOut(duration: 0.15) : .spring(response: 0.32, dampingFraction: 0.86)
    }

    private var isEditingRoot: Bool {
        selectedPage.id == model.configuration.root.id
    }

    public var body: some View {
        HSplitView {
            pageTreeSidebar
                .frame(minWidth: 145, idealWidth: 165, maxWidth: 210)

            ringAndItemEditor
                .frame(minWidth: 360, idealWidth: 440)

            RingLivePreviewView(
                model: model,
                page: selectedPage,
                canNavigateBack: !isEditingRoot,
                onNavigateIntoFolder: { folderID in
                    model.selectedPageID = folderID
                },
                onNavigateBack: {
                    if let parent = findParentPageID(of: selectedPage.id, in: model.configuration.root) {
                        model.selectedPageID = parent
                    } else {
                        model.selectedPageID = model.configuration.root.id
                    }
                }
            )
            .padding(14)
            .frame(minWidth: 260, idealWidth: 320)
        }
        .sheet(isPresented: Binding(
            get: { viewState.appPickerTargetRingID != nil },
            set: { if !$0 { viewState.appPickerTargetRingID = nil } }
        )) {
            if let ringID = viewState.appPickerTargetRingID {
                ApplicationPickerView(
                    iconCache: model.pickerIconCache,
                    existingPaths: model.applicationPaths(onPage: selectedPage.id),
                    loadApplications: { refresh in
                        await model.discoveredApplications(refresh: refresh)
                    },
                    browseForApplication: {
                        model.applicationService.chooseApplicationViaPanel()
                    },
                    onAdd: { apps in
                        model.addApplications(apps, toRing: ringID, onPage: selectedPage.id)
                        viewState.appPickerTargetRingID = nil
                    },
                    onCancel: {
                        viewState.appPickerTargetRingID = nil
                    }
                )
            }
        }
        .sheet(item: $viewState.shortcutSheetMode) { mode in
            ShortcutEditorSheetView(
                model: model,
                mode: mode,
                onSave: { reference in
                    let saved: Bool
                    switch mode {
                    case .create(let ringID, let pageID):
                        saved = model.addShortcut(reference, toRing: ringID, onPage: pageID) != nil
                    case .edit(let itemID, _):
                        saved = model.updateShortcut(itemID: itemID, with: reference)
                    }
                    if saved {
                        viewState.shortcutSheetMode = nil
                    }
                    return saved
                },
                onCancel: {
                    viewState.shortcutSheetMode = nil
                }
            )
        }
        .sheet(isPresented: Binding(
            get: { viewState.newFolderTargetRingID != nil },
            set: { if !$0 { viewState.newFolderTargetRingID = nil } }
        )) {
            newFolderSheet
        }
        .alert(
            "Delete Folder “\(viewState.pendingDeleteItem?.displayName ?? "")”?",
            isPresented: Binding(
                get: { viewState.pendingDeleteItem != nil },
                set: { if !$0 { viewState.pendingDeleteItem = nil } }
            )
        ) {
            Button("Delete Folder", role: .destructive) {
                if let item = viewState.pendingDeleteItem {
                    model.deleteItem(itemID: item.id)
                }
                viewState.pendingDeleteItem = nil
            }
            Button("Cancel", role: .cancel) {
                viewState.pendingDeleteItem = nil
            }
        } message: {
            if let page = viewState.pendingDeleteItem?.folderPage {
                Text("This will remove the virtual folder “\(page.name)” and all \(page.totalItemCount) nested launcher entries inside Orbital. Real macOS applications on your Mac will NOT be deleted or uninstalled.")
            }
        }
        .alert(
            "Delete Ring “\(viewState.pendingDeleteRing?.name ?? "")”?",
            isPresented: Binding(
                get: { viewState.pendingDeleteRing != nil },
                set: { if !$0 { viewState.pendingDeleteRing = nil } }
            )
        ) {
            Button("Delete Ring", role: .destructive) {
                if let ring = viewState.pendingDeleteRing {
                    model.deleteRing(ringID: ring.id, onPage: selectedPage.id)
                }
                viewState.pendingDeleteRing = nil
            }
            Button("Cancel", role: .cancel) {
                viewState.pendingDeleteRing = nil
            }
        } message: {
            if let ring = viewState.pendingDeleteRing {
                Text("This will remove “\(ring.name)” and its \(ring.items.count) launcher item(s) from Orbital. No real applications will be deleted from your Mac.")
            }
        }
        .onAppear {
            viewState.editingPageName = selectedPage.name
        }
        .onChange(of: model.selectedPageID) { _, _ in
            viewState.editingPageName = selectedPage.name
            viewState.endDrag()
        }
    }

    // MARK: - Page Hierarchy Tree

    private var pageTreeSidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Pages & Folders")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)

            Divider()

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(model.flattenedPages, id: \.page.id) { entry in
                        let isSelected = entry.page.id == selectedPage.id
                        Button {
                            model.selectedPageID = entry.page.id
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: entry.depth == 0 ? "circle.circle.fill" : (entry.page.symbolName ?? "folder.fill"))
                                    .foregroundStyle(isSelected ? .white : (entry.depth == 0 ? .accentColor : .blue))
                                    .frame(width: 16)
                                Text(entry.page.name)
                                    .lineLimit(1)
                                    .foregroundStyle(isSelected ? .white : .primary)
                                Spacer(minLength: 4)
                                Text("\(entry.page.directItemCount)")
                                    .font(.caption2)
                                    .foregroundStyle(isSelected ? .white.opacity(0.85) : .secondary)
                            }
                            .padding(.leading, CGFloat(entry.depth) * 14 + 8)
                            .padding(.trailing, 8)
                            .padding(.vertical, 6)
                            .background(
                                RoundedRectangle(cornerRadius: 6)
                                    .fill(isSelected ? Color.accentColor : Color.clear)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 6)
                                    .strokeBorder(Color.accentColor, lineWidth: 2)
                                    .opacity(viewState.targetedFolderID == entry.page.id ? 1 : 0)
                            )
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .animation(.easeOut(duration: 0.12), value: viewState.targetedFolderID == entry.page.id)
                        .onDrop(of: [.plainText], isTargeted: Binding(
                            get: { viewState.targetedFolderID == entry.page.id },
                            set: { targeted in
                                if targeted {
                                    viewState.targetedFolderID = entry.page.id
                                } else if viewState.targetedFolderID == entry.page.id {
                                    viewState.targetedFolderID = nil
                                }
                            }
                        )) { providers in
                            handleDropOntoFolder(providers: providers, targetPageID: entry.page.id)
                        }
                    }
                }
                .padding(8)
            }

            Divider()

            Text("Drag items onto rings or folders to move them.")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .padding(10)
        }
    }

    // MARK: - Ring & Item Editor

    private var ringAndItemEditor: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Header for current page / folder
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    if isEditingRoot {
                        Label("Root Launcher Page", systemImage: "circle.circle.fill")
                            .font(.headline)
                            .lineLimit(1)
                            .layoutPriority(1)
                    } else {
                        Button {
                            if let parent = findParentPageID(of: selectedPage.id, in: model.configuration.root) {
                                model.selectedPageID = parent
                            } else {
                                model.selectedPageID = model.configuration.root.id
                            }
                        } label: {
                            Image(systemName: "chevron.backward")
                        }
                        .help("Back to parent page")
                        .fixedSize()

                        TextField("Folder Name", text: $viewState.editingPageName)
                            .textFieldStyle(.roundedBorder)
                            .frame(minWidth: 110, maxWidth: 200)
                            .onSubmit {
                                model.renamePage(pageID: selectedPage.id, to: viewState.editingPageName)
                            }

                        Button("Rename") {
                            model.renamePage(pageID: selectedPage.id, to: viewState.editingPageName)
                        }
                        .disabled(viewState.editingPageName.trimmingCharacters(in: .whitespacesAndNewlines) == selectedPage.name)
                        .fixedSize()
                    }

                    Spacer(minLength: 4)

                    Button {
                        model.addRing(toPage: selectedPage.id)
                    } label: {
                        Label("Add Ring", systemImage: "plus.circle")
                    }
                    .fixedSize()
                }

                // Folder icon customization bar (when editing a folder)
                if !isEditingRoot {
                    HStack(spacing: 10) {
                        Image(nsImage: model.iconCache.folderIcon(for: selectedPage))
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                            .frame(width: 26, height: 26)

                        Button {
                            viewState.iconSearchQuery = ""
                            viewState.showFolderIconPopover = true
                        } label: {
                            let labelText = selectedPage.customIconFilename != nil
                                ? "Custom Image"
                                : OrbitalSymbols.label(forSymbol: selectedPage.symbolName)
                            Label("Icon: \(labelText)…", systemImage: "square.grid.2x2")
                        }
                        .controlSize(.small)
                        .popover(isPresented: $viewState.showFolderIconPopover, arrowEdge: .bottom) {
                            OrbitalSymbolPickerGridView(
                                selectedSymbol: selectedPage.customIconFilename == nil ? (selectedPage.symbolName ?? "folder.fill") : "",
                                searchQuery: $viewState.iconSearchQuery,
                                onSelect: { sym in
                                    model.setFolderSymbol(pageID: selectedPage.id, symbolName: sym)
                                    viewState.showFolderIconPopover = false
                                }
                            )
                            .frame(width: 390, height: 370)
                        }

                        Button("Custom Image…") {
                            chooseCustomFolderIcon(for: selectedPage.id)
                        }
                        .controlSize(.small)

                        if selectedPage.customIconFilename != nil {
                            Button("Clear Custom") {
                                model.clearCustomFolderIcon(pageID: selectedPage.id)
                            }
                            .controlSize(.small)
                        }
                        Spacer()
                    }
                }

                if let error = model.lastErrorMessage {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
            }
            .padding(12)

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if selectedPage.rings.isEmpty {
                        VStack(spacing: 8) {
                            Text("This page has no rings.")
                                .font(.headline)
                            Text("Click Add Ring to create an inner ring and add applications, shortcuts, or folders.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(32)
                    } else {
                        ForEach(Array(displayedRings.enumerated()), id: \.element.id) { ringIndex, ring in
                            ringCard(ring: ring, index: ringIndex, totalCount: displayedRings.count)
                        }
                    }
                }
                .padding(12)
                .animation(reorderAnimation, value: orderSignature)
            }
        }
    }

    @ViewBuilder
    private func ringCard(ring: OrbitalRing, index: Int, totalCount: Int) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Text("#\(index + 1)")
                    .font(.caption.monospacedDigit().weight(.semibold))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.secondary.opacity(0.14))
                    .clipShape(Capsule())
                    .fixedSize()

                if viewState.renamingRingID == ring.id {
                    TextField("Ring Name", text: $viewState.renamingRingText)
                        .textFieldStyle(.roundedBorder)
                        .frame(minWidth: 100, maxWidth: 170)
                        .onSubmit {
                            model.renameRing(ringID: ring.id, onPage: selectedPage.id, to: viewState.renamingRingText)
                            viewState.renamingRingID = nil
                        }
                    Button("Save") {
                        model.renameRing(ringID: ring.id, onPage: selectedPage.id, to: viewState.renamingRingText)
                        viewState.renamingRingID = nil
                    }
                    .controlSize(.small)
                    .fixedSize()
                } else {
                    Text(ring.name)
                        .font(.headline)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .layoutPriority(1)
                    Button {
                        viewState.renamingRingID = ring.id
                        viewState.renamingRingText = ring.name
                    } label: {
                        Image(systemName: "pencil")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .help("Rename ring")
                    .fixedSize()
                }

                Spacer(minLength: 4)

                HStack(spacing: 4) {
                    // Ring ordering (inner -> outer)
                    Button {
                        model.moveRing(onPage: selectedPage.id, from: index, by: -1)
                    } label: {
                        Image(systemName: "arrow.up")
                    }
                    .disabled(index == 0)
                    .controlSize(.small)
                    .help("Move ring inward")

                    Button {
                        model.moveRing(onPage: selectedPage.id, from: index, by: 1)
                    } label: {
                        Image(systemName: "arrow.down")
                    }
                    .disabled(index >= totalCount - 1)
                    .controlSize(.small)
                    .help("Move ring outward")

                    Button {
                        if viewState.expandedRingSettings.contains(ring.id) {
                            viewState.expandedRingSettings.remove(ring.id)
                        } else {
                            viewState.expandedRingSettings.insert(ring.id)
                        }
                    } label: {
                        Image(systemName: "slider.horizontal.3")
                    }
                    .controlSize(.small)
                    .help("Per-ring geometry overrides")

                    Button(role: .destructive) {
                        if ring.items.isEmpty {
                            model.deleteRing(ringID: ring.id, onPage: selectedPage.id)
                        } else {
                            viewState.pendingDeleteRing = ring
                        }
                    } label: {
                        Image(systemName: "trash")
                    }
                    .controlSize(.small)
                    .help("Delete ring")
                }
                .fixedSize()
            }

            if viewState.expandedRingSettings.contains(ring.id) {
                ringOverrideEditor(ring: ring)
            }

            // Items list inside ring
            if ring.items.isEmpty {
                Text("Empty ring — add an app, shortcut, or folder, or drop an item here.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
                    .background(Color.secondary.opacity(0.06))
                    .clipShape(RoundedRectangle(cornerRadius: 8))
            } else {
                VStack(spacing: 4) {
                    ForEach(Array(ring.items.enumerated()), id: \.element.id) { itemIndex, item in
                        itemRow(item: item, ring: ring, itemIndex: itemIndex)
                    }
                }
            }

            HStack(spacing: 8) {
                Button {
                    viewState.appPickerTargetRingID = ring.id
                } label: {
                    Label("Add App…", systemImage: "app.badge.plus")
                }
                .controlSize(.small)

                Button {
                    viewState.shortcutSheetMode = .create(ringID: ring.id, pageID: selectedPage.id)
                } label: {
                    Label("Add Shortcut…", systemImage: "link")
                }
                .controlSize(.small)

                Button {
                    viewState.newFolderName = ""
                    viewState.newFolderSymbol = "folder.fill"
                    viewState.iconSearchQuery = ""
                    viewState.newFolderTargetRingID = ring.id
                } label: {
                    Label("New Folder…", systemImage: "folder.badge.plus")
                }
                .controlSize(.small)

                Spacer()
                Text("\(ring.items.count) item\(ring.items.count == 1 ? "" : "s")")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(12)
        .background(Color(nsColor: .controlBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(isLandingRing(ring) ? Color.accentColor.opacity(0.85) : Color.secondary.opacity(0.18),
                        lineWidth: isLandingRing(ring) ? 1.5 : 1)
        )
        .animation(.easeOut(duration: 0.15), value: isLandingRing(ring))
        .onDrop(of: [.plainText], delegate: ReorderDropDelegate(
            onEnter: { previewDrag(toRing: ring.id, over: nil) },
            onPerform: { info in
                performReorderDrop(info: info, fallbackRingID: ring.id, fallbackIndex: nil)
            }
        ))
    }

    /// The ring that will receive the dragged item (highlighted while dragging).
    private func isLandingRing(_ ring: OrbitalRing) -> Bool {
        guard viewState.previewRings != nil, let dragging = viewState.draggingItemID else { return false }
        return ring.items.contains { $0.id == dragging }
    }

    @ViewBuilder
    private func itemRow(item: OrbitalItem, ring: OrbitalRing, itemIndex: Int) -> some View {
        let appResolution: ApplicationResolution? = {
            if case .application(let ref) = item.kind {
                return model.applicationService.resolve(ref)
            }
            return nil
        }()
        let shortcutResolution: ShortcutResolution? = {
            if case .shortcut(let ref) = item.kind {
                return model.shortcutService.resolve(ref)
            }
            return nil
        }()
        let isMissing = (appResolution?.isAvailable == false) || (shortcutResolution?.isAvailable == false)
        let rowIcon: NSImage = {
            switch item.kind {
            case .application(let ref):
                return model.iconCache.icon(for: ref, resolution: appResolution ?? model.applicationService.resolve(ref))
            case .shortcut(let ref):
                return model.iconCache.shortcutIcon(for: ref, resolution: shortcutResolution ?? model.shortcutService.resolve(ref))
            case .folder(let folderPage):
                return model.iconCache.folderIcon(for: folderPage)
            }
        }()

        HStack(spacing: 8) {
            Image(systemName: "line.3.horizontal")
                .foregroundStyle(.tertiary)
                .font(.caption)
                .fixedSize()

            Image(nsImage: rowIcon)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(width: 24, height: 24)
                .fixedSize()

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(item.displayName)
                        .font(.body)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .layoutPriority(1)

                    if item.isFolder {
                        Text("Folder")
                            .font(.caption2.weight(.medium))
                            .lineLimit(1)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Color.blue.opacity(0.16))
                            .foregroundStyle(.blue)
                            .clipShape(Capsule())
                            .fixedSize()
                    } else if isMissing {
                        Text("Missing")
                            .font(.caption2.weight(.medium))
                            .lineLimit(1)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Color.orange.opacity(0.20))
                            .foregroundStyle(.orange)
                            .clipShape(Capsule())
                            .fixedSize()
                    } else if case .shortcut(let ref) = item.kind {
                        Text(ref.targetKind == .url ? "Link" : "File")
                            .font(.caption2.weight(.medium))
                            .lineLimit(1)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Color.teal.opacity(0.16))
                            .foregroundStyle(.teal)
                            .clipShape(Capsule())
                            .fixedSize()
                    }
                }

                if case .application(let ref) = item.kind {
                    Text(ref.path)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                } else if case .shortcut(let ref) = item.kind {
                    Text(ref.displayDestination)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(ref.target)
                } else if case .folder(let folderPage) = item.kind {
                    Text("\(folderPage.rings.count) ring\(folderPage.rings.count == 1 ? "" : "s") · \(folderPage.directItemCount) item\(folderPage.directItemCount == 1 ? "" : "s")")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
            .layoutPriority(1)

            HStack(spacing: 4) {
                if isMissing {
                    if case .application = item.kind {
                        Button("Repair…") {
                            if let replacement = model.applicationService.chooseApplicationViaPanel() {
                                model.repairApplicationItem(itemID: item.id, with: replacement)
                            }
                        }
                        .controlSize(.small)
                        .fixedSize()
                    } else if case .shortcut(let ref) = item.kind, ref.targetKind == .filePath {
                        Button("Repair…") {
                            if let replacement = model.shortcutService.chooseFileOrFolderViaPanel() {
                                model.repairShortcutFilePath(itemID: item.id, newPath: replacement.path)
                            }
                        }
                        .controlSize(.small)
                        .fixedSize()
                    }
                }

                if case .shortcut(let ref) = item.kind {
                    Button {
                        viewState.shortcutSheetMode = .edit(itemID: item.id, existing: ref)
                    } label: {
                        Image(systemName: "pencil")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.borderless)
                    .help("Edit shortcut")
                }

                if case .folder(let folderPage) = item.kind {
                    Button {
                        model.selectedPageID = folderPage.id
                    } label: {
                        Image(systemName: "chevron.right.circle")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.borderless)
                    .help("Open folder")
                }

                Button {
                    model.reorderItem(itemID: item.id, inRing: ring.id, onPage: selectedPage.id, by: -1)
                } label: {
                    Image(systemName: "chevron.up")
                }
                .buttonStyle(.borderless)
                .disabled(itemIndex == 0)
                .help("Move earlier on ring")

                Button {
                    model.reorderItem(itemID: item.id, inRing: ring.id, onPage: selectedPage.id, by: 1)
                } label: {
                    Image(systemName: "chevron.down")
                }
                .buttonStyle(.borderless)
                .disabled(itemIndex >= ring.items.count - 1)
                .help("Move later on ring")

                moveMenu(for: item, currentRing: ring)

                Button(role: .destructive) {
                    if case .folder(let folderPage) = item.kind, !folderPage.isEmpty {
                        viewState.pendingDeleteItem = item
                    } else {
                        model.deleteItem(itemID: item.id)
                    }
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.borderless)
                .help("Remove from Orbital")
            }
            .fixedSize()
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(Color(nsColor: .windowBackgroundColor).opacity(0.65))
        .clipShape(RoundedRectangle(cornerRadius: 7))
        .opacity(isDragPlaceholder(item) ? 0.4 : 1)
        .overlay(
            // While dragging, the dragged row stays in its landing slot as a dashed placeholder.
            RoundedRectangle(cornerRadius: 7)
                .strokeBorder(Color.accentColor.opacity(0.8), style: StrokeStyle(lineWidth: 1.5, dash: [5, 3]))
                .opacity(isDragPlaceholder(item) ? 1 : 0)
        )
        .matchedGeometryEffect(id: item.id, in: rowNamespace)
        .onTapGesture(count: 2) {
            if case .folder(let folderPage) = item.kind {
                model.selectedPageID = folderPage.id
            } else if case .shortcut(let ref) = item.kind {
                viewState.shortcutSheetMode = .edit(itemID: item.id, existing: ref)
            }
        }
        .onDrag({
            viewState.beginDrag(item.id)
            return NSItemProvider(object: item.id.uuidString as NSString)
        }, preview: {
            dragPreview(name: item.displayName, icon: rowIcon)
        })
        .onDrop(of: [.plainText], delegate: ReorderDropDelegate(
            onEnter: { previewDrag(toRing: ring.id, over: item.id) },
            onPerform: { info in
                performReorderDrop(info: info, fallbackRingID: ring.id, fallbackIndex: itemIndex)
            }
        ))
    }

    private func isDragPlaceholder(_ item: OrbitalItem) -> Bool {
        viewState.previewRings != nil && viewState.draggingItemID == item.id
    }

    /// Compact chip that follows the pointer while dragging.
    private func dragPreview(name: String, icon: NSImage) -> some View {
        HStack(spacing: 8) {
            Image(nsImage: icon)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(width: 22, height: 22)
            Text(name)
                .font(.callout.weight(.medium))
                .lineLimit(1)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(Color(nsColor: .controlBackgroundColor))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(Color.accentColor.opacity(0.6), lineWidth: 1)
        )
    }

    /// "Move to" menu: other rings on this page, then every page/folder in the hierarchy.
    /// Destinations that would be a no-op or create a cycle are shown disabled instead of failing afterwards.
    @ViewBuilder
    private func moveMenu(for item: OrbitalItem, currentRing: OrbitalRing) -> some View {
        Menu {
            if selectedPage.rings.count > 1 {
                Section("Move to Ring") {
                    ForEach(selectedPage.rings) { destination in
                        Button {
                            model.moveItem(itemID: item.id, toPage: selectedPage.id, ringID: destination.id)
                        } label: {
                            Label(destination.name, systemImage: "circle.circle")
                                .labelStyle(.titleAndIcon)
                        }
                        .disabled(destination.id == currentRing.id)
                    }
                }
            }
            Section("Move to Folder") {
                ForEach(Self.folderDestinations(in: model.configuration.root), id: \.page.id) { destination in
                    Button {
                        model.moveItem(itemID: item.id, intoFolderPage: destination.page.id)
                    } label: {
                        Label(destination.path, systemImage: destination.symbolName)
                            .labelStyle(.titleAndIcon)
                    }
                    .disabled(!canMove(item, toPage: destination.page.id))
                }
            }
        } label: {
            Image(systemName: "arrow.forward.folder")
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Move to another ring or folder")
        .accessibilityLabel("Move \(item.displayName)")
    }

    /// Every page as a move destination, titled by its path ("Root", "Work", "Work › Design") so nesting is
    /// clear without indentation, with the folder's own symbol.
    static func folderDestinations(in root: OrbitalPage) -> [(page: OrbitalPage, path: String, symbolName: String)] {
        var result: [(page: OrbitalPage, path: String, symbolName: String)] = [(root, root.name, "circle.circle")]
        func visit(_ page: OrbitalPage, parentPath: String?) {
            for ring in page.rings {
                for item in ring.items {
                    guard case .folder(let child) = item.kind else { continue }
                    let path = parentPath.map { "\($0) › \(child.name)" } ?? child.name
                    result.append((child, path, child.symbolName ?? "folder"))
                    visit(child, parentPath: path)
                }
            }
        }
        visit(root, parentPath: nil)
        return result
    }

    private func canMove(_ item: OrbitalItem, toPage pageID: UUID) -> Bool {
        guard pageID != selectedPage.id else { return false }
        if case .failure = FolderNavigator.canMoveItem(item, toPage: pageID, in: model.configuration.root) {
            return false
        }
        return true
    }

    // MARK: - Live Drag Reordering

    /// Called as a drag enters a row (`itemID`) or a ring's background (`nil`): updates the preview order so rows
    /// slide apart (animated by the list's shared reorder animation).
    private func previewDrag(toRing ringID: UUID, over itemID: UUID?) {
        guard let dragged = viewState.draggingItemID else { return }
        let rings = viewState.previewRings ?? selectedPage.rings
        if let moved = RingDragReorder.moving(dragged, in: rings, toRing: ringID, over: itemID) {
            viewState.previewRings = moved
        } else if viewState.previewRings == nil, RingDragReorder.locate(dragged, in: rings) != nil {
            // First target is the row's own slot: start showing the placeholder without moving anything.
            viewState.previewRings = rings
        }
    }

    /// Commits the previewed position (one save, one undo step). Drags that did not start in this editor fall
    /// back to the item ID carried on the pasteboard.
    private func performReorderDrop(info: DropInfo, fallbackRingID: UUID, fallbackIndex: Int?) -> Bool {
        guard let dragged = viewState.draggingItemID else {
            return handleDropOntoRing(
                providers: info.itemProviders(for: [.plainText]),
                targetRingID: fallbackRingID,
                insertIndex: fallbackIndex
            )
        }
        if let rings = viewState.previewRings,
           let position = RingDragReorder.locate(dragged, in: rings) {
            // Saving first means the saved order already equals the preview when the preview is cleared,
            // so nothing jumps.
            model.moveItem(
                itemID: dragged,
                toPage: selectedPage.id,
                ringID: rings[position.ringIndex].id,
                at: position.itemIndex
            )
        }
        viewState.endDrag()
        return true
    }

    @ViewBuilder
    private func ringOverrideEditor(ring: OrbitalRing) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Per-Ring Overrides")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Reset to Auto") {
                    model.updateRingOverrides(
                        ringID: ring.id,
                        onPage: selectedPage.id,
                        iconSize: nil,
                        radius: nil,
                        spacing: nil,
                        startAngle: nil
                    )
                }
                .controlSize(.mini)
            }

            HStack {
                Toggle("Icon Size", isOn: Binding(
                    get: { ring.iconSizeOverride != nil },
                    set: { enabled in
                        model.updateRingOverrides(
                            ringID: ring.id,
                            onPage: selectedPage.id,
                            iconSize: enabled ? model.configuration.appearance.iconSize : nil,
                            radius: ring.radiusOverride,
                            spacing: ring.minimumItemSpacingOverride,
                            startAngle: ring.startingAngleDegreesOverride
                        )
                    }
                ))
                .frame(width: 110, alignment: .leading)
                if let iconVal = ring.iconSizeOverride {
                    Slider(
                        value: Binding(
                            get: { iconVal },
                            set: { v in
                                model.updateRingOverrides(
                                    ringID: ring.id,
                                    onPage: selectedPage.id,
                                    iconSize: v.rounded(),
                                    radius: ring.radiusOverride,
                                    spacing: ring.minimumItemSpacingOverride,
                                    startAngle: ring.startingAngleDegreesOverride,
                                    coalescing: true
                                )
                            }
                        ),
                        in: AppearanceConfiguration.iconSizeRange
                    )
                    Text("\(Int(iconVal)) pt").font(.caption.monospacedDigit()).frame(width: 42, alignment: .trailing)
                } else {
                    Text("Auto (\(Int(model.configuration.appearance.iconSize)) pt)").font(.caption).foregroundStyle(.secondary)
                }
            }

            HStack {
                Toggle("Radius", isOn: Binding(
                    get: { ring.radiusOverride != nil },
                    set: { enabled in
                        model.updateRingOverrides(
                            ringID: ring.id,
                            onPage: selectedPage.id,
                            iconSize: ring.iconSizeOverride,
                            radius: enabled ? 120 : nil,
                            spacing: ring.minimumItemSpacingOverride,
                            startAngle: ring.startingAngleDegreesOverride
                        )
                    }
                ))
                .frame(width: 110, alignment: .leading)
                if let radVal = ring.radiusOverride {
                    Slider(
                        value: Binding(
                            get: { radVal },
                            set: { v in
                                model.updateRingOverrides(
                                    ringID: ring.id,
                                    onPage: selectedPage.id,
                                    iconSize: ring.iconSizeOverride,
                                    radius: v.rounded(),
                                    spacing: ring.minimumItemSpacingOverride,
                                    startAngle: ring.startingAngleDegreesOverride,
                                    coalescing: true
                                )
                            }
                        ),
                        in: 60...420
                    )
                    Text("\(Int(radVal)) pt").font(.caption.monospacedDigit()).frame(width: 42, alignment: .trailing)
                } else {
                    Text("Auto (non-overlapping)").font(.caption).foregroundStyle(.secondary)
                }
            }

            HStack {
                Toggle("Start Angle", isOn: Binding(
                    get: { ring.startingAngleDegreesOverride != nil },
                    set: { enabled in
                        model.updateRingOverrides(
                            ringID: ring.id,
                            onPage: selectedPage.id,
                            iconSize: ring.iconSizeOverride,
                            radius: ring.radiusOverride,
                            spacing: ring.minimumItemSpacingOverride,
                            startAngle: enabled ? model.configuration.appearance.startingAngleDegrees : nil
                        )
                    }
                ))
                .frame(width: 110, alignment: .leading)
                if let angleVal = ring.startingAngleDegreesOverride {
                    Slider(
                        value: Binding(
                            get: { AppearanceConfiguration.normalizedSliderAngle(angleVal) },
                            set: { v in
                                model.updateRingOverrides(
                                    ringID: ring.id,
                                    onPage: selectedPage.id,
                                    iconSize: ring.iconSizeOverride,
                                    radius: ring.radiusOverride,
                                    spacing: ring.minimumItemSpacingOverride,
                                    startAngle: v.rounded(),
                                    coalescing: true
                                )
                            }
                        ),
                        in: -180...180
                    )
                    Text("\(Int(AppearanceConfiguration.normalizedSliderAngle(angleVal)))°").font(.caption.monospacedDigit()).frame(width: 42, alignment: .trailing)
                } else {
                    Text("Auto (\(Int(model.configuration.appearance.startingAngleDegrees))°)").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .padding(10)
        .background(Color.secondary.opacity(0.08))
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }

    private var newFolderSheet: some View {
        let previewPage = OrbitalPage(
            name: viewState.newFolderName.isEmpty ? "Folder" : viewState.newFolderName,
            rings: [],
            symbolName: viewState.newFolderSymbol
        )
        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                Image(nsImage: OrbitalSymbols.makeFolderIcon(page: previewPage, customImage: nil, targetSize: 64))
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 44, height: 44)

                VStack(alignment: .leading, spacing: 4) {
                    Text("New Virtual Folder")
                        .font(.headline)
                    TextField("Folder name (e.g. Social, Development, Video)", text: $viewState.newFolderName)
                        .textFieldStyle(.roundedBorder)
                }
            }

            Divider()

            OrbitalSymbolPickerGridView(
                selectedSymbol: viewState.newFolderSymbol,
                searchQuery: $viewState.iconSearchQuery,
                onSelect: { sym in
                    viewState.newFolderSymbol = sym
                }
            )
            .frame(height: 310)

            Divider()

            HStack {
                Text("Selected: \(OrbitalSymbols.label(forSymbol: viewState.newFolderSymbol))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Cancel") {
                    viewState.newFolderTargetRingID = nil
                }
                .keyboardShortcut(.cancelAction)
                Button("Create Folder") {
                    if let ringID = viewState.newFolderTargetRingID {
                        _ = model.addFolder(named: viewState.newFolderName, symbolName: viewState.newFolderSymbol, toRing: ringID, onPage: selectedPage.id)
                    }
                    viewState.newFolderTargetRingID = nil
                }
                .keyboardShortcut(.defaultAction)
                .disabled(viewState.newFolderName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(18)
        .frame(width: 450)
    }

    // MARK: - Helpers

    private func chooseCustomFolderIcon(for pageID: UUID) {
        let panel = NSOpenPanel()
        panel.title = "Choose Folder Icon Image"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.png, .jpeg, .icns, .tiff]
        if panel.runModal() == .OK, let url = panel.url {
            model.importCustomFolderIcon(pageID: pageID, from: url)
        }
    }

    private func handleDropOntoRing(providers: [NSItemProvider], targetRingID: UUID, insertIndex: Int?) -> Bool {
        guard let provider = providers.first, provider.canLoadObject(ofClass: NSString.self) else { return false }
        let targetPageID = selectedPage.id
        _ = provider.loadObject(ofClass: NSString.self) { object, _ in
            guard let ns = object as? NSString, let itemID = UUID(uuidString: ns as String) else { return }
            Task { @MainActor in
                model.moveItem(itemID: itemID, toPage: targetPageID, ringID: targetRingID, at: insertIndex)
            }
        }
        return true
    }

    private func handleDropOntoFolder(providers: [NSItemProvider], targetPageID: UUID) -> Bool {
        if let dragged = viewState.draggingItemID {
            viewState.endDrag()
            withAnimation(reorderAnimation) {
                model.moveItem(itemID: dragged, intoFolderPage: targetPageID)
            }
            return true
        }
        guard let provider = providers.first, provider.canLoadObject(ofClass: NSString.self) else { return false }
        _ = provider.loadObject(ofClass: NSString.self) { object, _ in
            guard let ns = object as? NSString, let itemID = UUID(uuidString: ns as String) else { return }
            Task { @MainActor in
                model.moveItem(itemID: itemID, intoFolderPage: targetPageID)
            }
        }
        return true
    }

    private func findParentPageID(of targetID: UUID, in current: OrbitalPage) -> UUID? {
        for ring in current.rings {
            for item in ring.items {
                if case .folder(let child) = item.kind {
                    if child.id == targetID { return current.id }
                    if let found = findParentPageID(of: targetID, in: child) {
                        return found
                    }
                }
            }
        }
        return nil
    }
}

/// Searchable, categorized grid picker displaying all built-in SF Symbol icons for folders and shortcuts.
struct OrbitalSymbolPickerGridView: View {
    let selectedSymbol: String
    @Binding var searchQuery: String
    let onSelect: (String) -> Void

    private var filteredCategories: [FolderIconCategory] {
        OrbitalSymbols.filteredFolderIconCategories(matching: searchQuery)
    }

    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                TextField("Search icons (e.g. social, dev, video, music)…", text: $searchQuery)
                    .textFieldStyle(.plain)
                if !searchQuery.isEmpty {
                    Button {
                        searchQuery = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(7)
            .background(Color(nsColor: .controlBackgroundColor))
            .clipShape(RoundedRectangle(cornerRadius: 7))

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    if filteredCategories.isEmpty {
                        Text("No matching icons")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .center)
                            .padding(.vertical, 24)
                    } else {
                        ForEach(filteredCategories) { category in
                            VStack(alignment: .leading, spacing: 6) {
                                Text(category.title)
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.secondary)

                                LazyVGrid(columns: [GridItem(.adaptive(minimum: 42, maximum: 48), spacing: 6)], spacing: 6) {
                                    ForEach(category.presets) { preset in
                                        let isSelected = preset.symbolName == selectedSymbol
                                        let tintColor = Color(
                                            red: Double(category.topColor.0),
                                            green: Double(category.topColor.1),
                                            blue: Double(category.topColor.2)
                                        )
                                        Button {
                                            onSelect(preset.symbolName)
                                        } label: {
                                            ZStack {
                                                RoundedRectangle(cornerRadius: 8)
                                                    .fill(isSelected ? tintColor.opacity(0.28) : Color.secondary.opacity(0.08))
                                                    .overlay(
                                                        RoundedRectangle(cornerRadius: 8)
                                                            .stroke(isSelected ? tintColor : Color.clear, lineWidth: 1.5)
                                                    )
                                                Image(systemName: preset.symbolName)
                                                    .font(.system(size: 16, weight: .semibold))
                                                    .foregroundStyle(isSelected ? tintColor : .primary)
                                            }
                                            .frame(width: 42, height: 36)
                                        }
                                        .buttonStyle(.plain)
                                        .help("\(preset.label) (\(category.title))")
                                    }
                                }
                            }
                        }
                    }
                }
                .padding(.vertical, 4)
            }
        }
        .padding(10)
    }
}
