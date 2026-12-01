import AppKit
import SwiftUI
import UniformTypeIdentifiers

public enum ShortcutEditorSheetMode: Identifiable, Equatable {
    case create(ringID: UUID, pageID: UUID)
    case edit(itemID: UUID, existing: ShortcutReference)

    public var id: String {
        switch self {
        case .create(let ringID, _): return "create-\(ringID.uuidString)"
        case .edit(let itemID, _): return "edit-\(itemID.uuidString)"
        }
    }
}

private enum ShortcutIconMode: String, CaseIterable, Identifiable {
    case automatic
    case symbol
    case customImage

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .automatic: return "Auto"
        case .symbol: return "Symbol"
        case .customImage: return "Custom Image"
        }
    }
}

@MainActor
private final class ShortcutEditorState: ObservableObject {
    @Published var targetKind: ShortcutTargetKind
    @Published var urlInput: String
    @Published var filePathInput: String
    @Published var name: String
    @Published var didManuallyEditName: Bool
    @Published var iconMode: ShortcutIconMode
    @Published var symbolName: String
    @Published var customIconFilename: String?
    @Published var badgeAccent: LauncherAccent?
    @Published var iconSearchQuery = ""

    @Published var isFetchingFavicon = false
    @Published var fetchErrorMessage: String?
    @Published var fetchStatusMessage: String?
    @Published var saveErrorMessage: String?

    var temporaryImportedIcons = Set<String>()
    var didCommit = false
    var fetchTask: Task<Void, Never>?

    /// Last rendered header preview. The body re-evaluates on every keystroke; without this each one would
    /// re-read the custom icon from disk and build a fresh icon image.
    private var previewCache: (key: String, image: NSImage)?

    func cachedPreview(key: String, render: () -> NSImage) -> NSImage {
        if let previewCache, previewCache.key == key {
            return previewCache.image
        }
        let image = render()
        previewCache = (key, image)
        return image
    }

    var activeTargetInput: String {
        targetKind == .url ? urlInput : filePathInput
    }

    init(mode: ShortcutEditorSheetMode) {
        switch mode {
        case .create:
            self.targetKind = .url
            self.urlInput = ""
            self.filePathInput = ""
            self.name = ""
            self.didManuallyEditName = false
            self.iconMode = .automatic
            self.symbolName = "globe"
            self.customIconFilename = nil
            self.badgeAccent = nil
        case .edit(_, let existing):
            self.targetKind = existing.targetKind
            self.urlInput = existing.targetKind == .url ? existing.target : ""
            self.filePathInput = existing.targetKind == .filePath ? existing.target : ""
            self.name = existing.name
            self.didManuallyEditName = true
            if existing.customIconFilename != nil {
                self.iconMode = .customImage
            } else if existing.symbolName != nil {
                self.iconMode = .symbol
            } else {
                self.iconMode = .automatic
            }
            self.symbolName = existing.symbolName ?? "globe"
            self.customIconFilename = existing.customIconFilename
            self.badgeAccent = existing.badgeAccent
        }
    }

    func cancelFetch() {
        fetchTask?.cancel()
        fetchTask = nil
        isFetchingFavicon = false
    }
}

extension ShortcutEditorState {
    /// Rendered header preview for the current draft, cached by everything that affects how it looks.
    func previewIcon(
        for draft: ShortcutReference,
        normalizedTarget: String?,
        configStore: ConfigurationStore,
        shortcutService: ShortcutService
    ) -> NSImage {
        let isFileWithFinderIcon = draft.targetKind == .filePath && draft.symbolName == nil && draft.customIconFilename == nil
        // Never touch a network path here: the preview re-renders while the user types.
        let isNetworkPath = isFileWithFinderIcon && normalizedTarget.map { shortcutService.isSlowPath($0) } == true
        let fileExists = isFileWithFinderIcon && !isNetworkPath
            && normalizedTarget.map { FileManager.default.fileExists(atPath: $0) } == true
        let key = [
            draft.targetKind.rawValue, draft.target, draft.name, draft.symbolName ?? "", draft.customIconFilename ?? "",
            draft.badgeAccent?.rawValue ?? "", fileExists ? "1" : "0", isNetworkPath ? "net" : ""
        ].joined(separator: "\u{1F}")

        return cachedPreview(key: key) {
            if isFileWithFinderIcon {
                if isNetworkPath, let path = normalizedTarget {
                    let ext = (path as NSString).pathExtension
                    return NSWorkspace.shared.icon(for: ext.isEmpty ? .folder : (UTType(filenameExtension: ext) ?? .data))
                }
                if fileExists, let path = normalizedTarget {
                    return NSWorkspace.shared.icon(forFile: path)
                }
                if !filePathInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    return OrbitalSymbols.makeMissingShortcutIcon(targetSize: 64)
                }
                return NSWorkspace.shared.icon(for: .folder)
            }
            var customImage: NSImage?
            if let filename = draft.customIconFilename,
               let url = configStore.customIconURL(for: filename),
               FileManager.default.fileExists(atPath: url.path) {
                customImage = NSImage(contentsOf: url)
            }
            return OrbitalSymbols.makeShortcutIcon(shortcut: draft, customImage: customImage, targetSize: 64)
        }
    }
}

/// Native sheet for creating or editing a URL or local file/folder shortcut, including icon customization
/// and an explicit manual "Fetch Site Icon" action for websites.
struct ShortcutEditorSheetView: View {
    @ObservedObject var model: OrbitalAppModel
    let mode: ShortcutEditorSheetMode
    /// Saves the shortcut and closes the sheet; returns false (leaving the sheet open) when the edit was rejected.
    let onSave: (ShortcutReference) -> Bool
    let onCancel: () -> Void

    @StateObject private var state: ShortcutEditorState

    init(
        model: OrbitalAppModel,
        mode: ShortcutEditorSheetMode,
        onSave: @escaping (ShortcutReference) -> Bool,
        onCancel: @escaping () -> Void
    ) {
        self.model = model
        self.mode = mode
        self.onSave = onSave
        self.onCancel = onCancel
        self._state = StateObject(wrappedValue: ShortcutEditorState(mode: mode))
    }

    private var isEditing: Bool {
        if case .edit = mode { return true }
        return false
    }

    private var normalizedTarget: String? {
        switch state.targetKind {
        case .url:
            return ShortcutService.normalizeURLString(state.urlInput)
        case .filePath:
            let expanded = ShortcutService.expandTildePath(state.filePathInput)
            return ConfigurationValidator.isValidShortcutFilePath(expanded) ? expanded : nil
        }
    }

    private var validationError: String? {
        let trimmed = state.activeTargetInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return ShortcutService.validationMessage(forTarget: state.activeTargetInput, kind: state.targetKind)
    }

    private var isWebURLTarget: Bool {
        guard state.targetKind == .url,
              let normalized = normalizedTarget,
              let url = URL(string: normalized),
              let scheme = url.scheme?.lowercased(),
              (scheme == "http" || scheme == "https"),
              let host = url.host, !host.isEmpty else {
            return false
        }
        return true
    }

    private var filePathExistsOnDisk: Bool {
        guard state.targetKind == .filePath, let path = normalizedTarget else { return true }
        // Network paths are not checked while typing (an unreachable share could hang the sheet); the launcher
        // checks them in the background instead.
        if model.shortcutService.isSlowPath(path) { return true }
        return FileManager.default.fileExists(atPath: path)
    }

    private var canSubmit: Bool {
        !state.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && normalizedTarget != nil
            && !state.isFetchingFavicon
    }

    private var draftReference: ShortcutReference {
        let trimmedName = state.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveName = trimmedName.isEmpty
            ? (ShortcutService.suggestedName(forTarget: state.activeTargetInput, kind: state.targetKind) ?? "Shortcut")
            : trimmedName
        let effectiveTarget = normalizedTarget ?? state.activeTargetInput.trimmingCharacters(in: .whitespacesAndNewlines)

        let effectiveSymbol: String?
        let effectiveCustomIcon: String?
        switch state.iconMode {
        case .automatic:
            effectiveSymbol = nil
            effectiveCustomIcon = nil
        case .symbol:
            effectiveSymbol = state.symbolName
            effectiveCustomIcon = nil
        case .customImage:
            effectiveSymbol = nil
            effectiveCustomIcon = state.customIconFilename
        }

        return ShortcutReference(
            name: effectiveName,
            targetKind: state.targetKind,
            target: effectiveTarget,
            symbolName: effectiveSymbol,
            customIconFilename: effectiveCustomIcon,
            badgeAccent: state.badgeAccent
        )
    }

    private var previewIcon: NSImage {
        state.previewIcon(
            for: draftReference,
            normalizedTarget: normalizedTarget,
            configStore: model.configStore,
            shortcutService: model.shortcutService
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            // Header with live icon preview
            HStack(spacing: 12) {
                Image(nsImage: previewIcon)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 48, height: 48)

                VStack(alignment: .leading, spacing: 2) {
                    Text(isEditing ? "Edit Shortcut" : "Add Shortcut")
                        .font(.headline)
                    Text(headerSubtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer()
            }

            Divider()

            // Target type picker
            Picker("Type", selection: $state.targetKind) {
                ForEach(ShortcutTargetKind.allCases, id: \.self) { kind in
                    Text(kind.displayName).tag(kind)
                }
            }
            .pickerStyle(.segmented)
            .onChange(of: state.targetKind) { _, _ in
                state.cancelFetch()
                state.fetchErrorMessage = nil
                state.fetchStatusMessage = nil
                state.saveErrorMessage = nil
                if !isEditing && !state.didManuallyEditName {
                    state.name = ShortcutService.suggestedName(forTarget: state.activeTargetInput, kind: state.targetKind) ?? ""
                }
            }

            // Target input field
            VStack(alignment: .leading, spacing: 5) {
                if state.targetKind == .url {
                    Text("Website or URL")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                    TextField("https://facebook.com or app://...", text: $state.urlInput)
                        .textFieldStyle(.roundedBorder)
                        .onChange(of: state.urlInput) { _, newValue in
                            // An icon still downloading for the previous URL would belong to the wrong site.
                            state.cancelFetch()
                            state.fetchErrorMessage = nil
                            state.fetchStatusMessage = nil
                            state.saveErrorMessage = nil
                            updateSuggestedNameIfNeeded(for: newValue)
                        }
                        .onSubmit {
                            if canSubmit { commitAndClose() }
                        }

                    if let error = validationError {
                        Label(error, systemImage: "exclamationmark.triangle.fill")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    } else if let normalized = normalizedTarget {
                        let trimmedRaw = state.urlInput.trimmingCharacters(in: .whitespacesAndNewlines)
                        let helper = isWebURLTarget
                            ? (normalized != trimmedRaw
                                ? "Opens \(normalized) in your default browser."
                                : "Opens in your macOS default browser.")
                            : "Opens via the registered macOS app for this URL scheme."
                        Text(helper)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                } else {
                    Text("File or Folder Path")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                    HStack(spacing: 8) {
                        TextField("~/Documents/Projects", text: $state.filePathInput)
                            .textFieldStyle(.roundedBorder)
                            .onChange(of: state.filePathInput) { _, newValue in
                                updateSuggestedNameIfNeeded(for: newValue)
                            }
                            .onSubmit {
                                if canSubmit { commitAndClose() }
                            }
                        Button("Browse…") {
                            if let chosen = model.shortcutService.chooseFileOrFolderViaPanel() {
                                state.filePathInput = chosen.path
                                if !state.didManuallyEditName || state.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                    state.name = chosen.displayName
                                }
                            }
                        }
                        .fixedSize()
                    }

                    if let error = validationError {
                        Label(error, systemImage: "exclamationmark.triangle.fill")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    } else if normalizedTarget != nil && !filePathExistsOnDisk {
                        Label("This path does not currently exist on this Mac.", systemImage: "exclamationmark.triangle.fill")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                }
            }

            // Display name field
            VStack(alignment: .leading, spacing: 5) {
                Text("Name")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                TextField(
                    state.targetKind == .url ? "Shortcut name (e.g. Facebook, GitHub)" : "Shortcut name (e.g. Projects, Budget)",
                    text: Binding(
                        get: { state.name },
                        set: { newValue in
                            state.name = newValue
                            state.didManuallyEditName = !newValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        }
                    )
                )
                .textFieldStyle(.roundedBorder)
                .onSubmit {
                    if canSubmit { commitAndClose() }
                }
            }

            Divider()

            // Icon appearance options
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Text("Icon")
                        .font(.subheadline.weight(.semibold))
                    Spacer()
                    Picker("Icon Style", selection: $state.iconMode) {
                        ForEach(ShortcutIconMode.allCases) { option in
                            Text(option.displayName).tag(option)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .frame(width: 240)
                }

                // Manual opt-in Fetch Site Icon row for http/https URLs
                if state.targetKind == .url {
                    HStack(spacing: 8) {
                        Button {
                            fetchSiteIcon()
                        } label: {
                            HStack(spacing: 6) {
                                if state.isFetchingFavicon {
                                    ProgressView()
                                        .controlSize(.small)
                                        .scaleEffect(0.8)
                                } else {
                                    Image(systemName: "arrow.down.circle")
                                }
                                Text(state.isFetchingFavicon ? "Fetching Site Icon…" : "Fetch Site Icon")
                            }
                        }
                        .controlSize(.small)
                        .disabled(!isWebURLTarget || state.isFetchingFavicon)

                        if state.isFetchingFavicon {
                            // Saving is blocked while fetching, so a slow site must never trap the user.
                            Button("Stop") {
                                state.cancelFetch()
                            }
                            .controlSize(.small)
                        } else {
                            Text("Manual only — downloads and saves locally.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }

                    if let fetchErr = state.fetchErrorMessage {
                        Label(fetchErr, systemImage: "exclamationmark.triangle.fill")
                            .font(.caption)
                            .foregroundStyle(.orange)
                            .fixedSize(horizontal: false, vertical: true)
                    } else if let fetchOK = state.fetchStatusMessage {
                        Label(fetchOK, systemImage: "checkmark.circle.fill")
                            .font(.caption)
                            .foregroundStyle(.green)
                    }
                }

                switch state.iconMode {
                case .automatic:
                    if state.targetKind == .url {
                        badgeColorPickerRow
                        Text("Automatically creates a crisp site monogram or scheme symbol offline.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        Text("Uses the native macOS Finder icon for this file or folder.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                case .symbol:
                    badgeColorPickerRow
                    OrbitalSymbolPickerGridView(
                        selectedSymbol: state.symbolName,
                        searchQuery: $state.iconSearchQuery,
                        onSelect: { sym in
                            state.symbolName = sym
                        }
                    )
                    .frame(height: 220)
                    .background(Color(nsColor: .windowBackgroundColor).opacity(0.5))
                    .clipShape(RoundedRectangle(cornerRadius: 8))

                case .customImage:
                    HStack(spacing: 8) {
                        Button("Choose Image…") {
                            chooseCustomImage()
                        }
                        .controlSize(.small)

                        if state.customIconFilename != nil {
                            Button("Clear Image") {
                                state.customIconFilename = nil
                                state.fetchStatusMessage = nil
                                state.iconMode = .automatic
                            }
                            .controlSize(.small)
                        }
                        Spacer()
                    }
                    Text("Custom and fetched icons are stored locally as 256×256 PNGs and included in configuration backups.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Divider()

            if let saveError = state.saveErrorMessage {
                Label(saveError, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack {
                if state.iconMode == .symbol {
                    Text("Symbol: \(OrbitalSymbols.label(forSymbol: state.symbolName))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Cancel") {
                    cancelAndClose()
                }
                .keyboardShortcut(.cancelAction)

                Button(isEditing ? "Save Changes" : "Add Shortcut") {
                    commitAndClose()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(!canSubmit)
            }
        }
        .padding(18)
        .frame(width: 490)
        .onDisappear {
            state.cancelFetch()
            if !state.didCommit {
                model.discardUnreferencedTemporaryIcons(state.temporaryImportedIcons)
            }
        }
    }

    private var headerSubtitle: String {
        if let target = normalizedTarget {
            return ShortcutReference(name: state.name, targetKind: state.targetKind, target: target).displayDestination
        }
        return state.targetKind == .url
            ? "Quickly open a website or app URL from the ring"
            : "Quickly open a local file or folder from the ring"
    }

    private var badgeColorPickerRow: some View {
        HStack(spacing: 6) {
            Text("Tile Colour")
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
                .frame(width: 68, alignment: .leading)

            // Auto (nil) option
            Button {
                state.badgeAccent = nil
            } label: {
                ZStack {
                    Circle()
                        .fill(AngularGradient(
                            colors: [.blue, .teal, .green, .orange, .pink, .purple, .blue],
                            center: .center
                        ))
                        .frame(width: 16, height: 16)
                    Circle()
                        .stroke(Color.primary.opacity(state.badgeAccent == nil ? 0.85 : 0), lineWidth: 2)
                        .frame(width: 22, height: 22)
                }
                .frame(width: 24, height: 24)
            }
            .buttonStyle(.plain)
            .help("Automatic colour")

            ForEach(LauncherAccent.allCases.filter { $0 != .system }, id: \.self) { accent in
                let isSelected = state.badgeAccent == accent
                Button {
                    state.badgeAccent = accent
                } label: {
                    ZStack {
                        Circle()
                            .fill(accent.swiftUIColor)
                            .frame(width: 16, height: 16)
                        Circle()
                            .stroke(Color.primary.opacity(isSelected ? 0.85 : 0), lineWidth: 2)
                            .frame(width: 22, height: 22)
                    }
                    .frame(width: 24, height: 24)
                }
                .buttonStyle(.plain)
                .help(accent.displayName)
            }
            Spacer()
        }
    }

    private func updateSuggestedNameIfNeeded(for rawTarget: String) {
        guard !state.didManuallyEditName else { return }
        if let suggested = ShortcutService.suggestedName(forTarget: rawTarget, kind: state.targetKind) {
            state.name = suggested
        }
    }

    private func chooseCustomImage() {
        let panel = NSOpenPanel()
        panel.title = "Choose Shortcut Icon Image"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.png, .jpeg, .icns, .tiff]
        if panel.runModal() == .OK, let url = panel.url {
            do {
                let filename = try model.importCustomShortcutIcon(from: url)
                state.temporaryImportedIcons.insert(filename)
                state.customIconFilename = filename
                state.iconMode = .customImage
                state.fetchErrorMessage = nil
                state.fetchStatusMessage = "Custom icon imported."
            } catch {
                state.fetchErrorMessage = error.localizedDescription
            }
        }
    }

    private func fetchSiteIcon() {
        guard isWebURLTarget, let target = normalizedTarget else { return }
        state.cancelFetch()
        state.isFetchingFavicon = true
        state.fetchErrorMessage = nil
        state.fetchStatusMessage = nil

        let model = model
        let state = state
        state.fetchTask = Task { @MainActor in
            do {
                let filename = try await model.fetchAndImportSiteIcon(for: target)
                guard !Task.isCancelled else {
                    model.discardUnreferencedTemporaryIcons([filename])
                    return
                }
                state.temporaryImportedIcons.insert(filename)
                state.customIconFilename = filename
                state.iconMode = .customImage
                state.isFetchingFavicon = false
                state.fetchStatusMessage = "Site icon saved locally."
                state.fetchTask = nil
            } catch {
                // A cancelled fetch was stopped on purpose (Stop, a URL or type change, or the sheet closing),
                // and a newer fetch may already be running: leave the state alone.
                guard !Task.isCancelled, !(error is CancellationError) else { return }
                state.isFetchingFavicon = false
                state.fetchErrorMessage = error.localizedDescription
                state.fetchTask = nil
            }
        }
    }

    private func commitAndClose() {
        guard canSubmit else { return }
        state.cancelFetch()
        state.saveErrorMessage = nil
        let finalRef = draftReference

        state.didCommit = true
        guard onSave(finalRef) else {
            // Keep the sheet (and every icon it imported) so the user can fix the problem instead of losing their input.
            state.didCommit = false
            state.saveErrorMessage = model.lastErrorMessage ?? "Could not save this shortcut."
            return
        }

        // Remove any intermediate icons fetched/imported in this sheet that weren't kept.
        var unused = state.temporaryImportedIcons
        if let kept = finalRef.customIconFilename {
            unused.remove(kept)
        }
        model.discardUnreferencedTemporaryIcons(unused)
        state.temporaryImportedIcons.removeAll()
    }

    private func cancelAndClose() {
        state.cancelFetch()
        model.discardUnreferencedTemporaryIcons(state.temporaryImportedIcons)
        state.temporaryImportedIcons.removeAll()
        onCancel()
    }
}
