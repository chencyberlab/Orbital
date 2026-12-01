import AppKit
import SwiftUI
import UniformTypeIdentifiers

@MainActor
private final class SettingsRootViewState: ObservableObject {
    @Published var showResetConfirmation = false
    @Published var pendingImportURL: URL?
}

public struct SettingsRootView: View {
    @ObservedObject var model: OrbitalAppModel
    @StateObject private var viewState = SettingsRootViewState()

    public init(model: OrbitalAppModel) {
        self.model = model
    }

    public var body: some View {
        NavigationSplitView {
            List(SettingsSection.allCases, selection: $model.selectedSection) { section in
                Label(section.title, systemImage: section.symbolName)
                    .tag(section)
            }
            .navigationSplitViewColumnWidth(min: 148, ideal: 162, max: 185)
        } detail: {
            detailContent
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .alert("Reset Configuration to Defaults?", isPresented: $viewState.showResetConfirmation) {
            Button("Reset", role: .destructive) {
                model.resetToStarterConfiguration()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This replaces your current rings, virtual folders, appearance, and shortcut settings in Orbital with starter defaults. Real applications on your Mac are never affected.")
        }
        .alert(
            "Replace Current Configuration?",
            isPresented: Binding(
                get: { viewState.pendingImportURL != nil },
                set: { if !$0 { viewState.pendingImportURL = nil } }
            )
        ) {
            Button("Import & Replace", role: .destructive) {
                if let url = viewState.pendingImportURL {
                    _ = model.importConfiguration(from: url)
                }
                viewState.pendingImportURL = nil
            }
            Button("Cancel", role: .cancel) {
                viewState.pendingImportURL = nil
            }
        } message: {
            if let url = viewState.pendingImportURL {
                Text("Importing “\(url.lastPathComponent)” will replace your current Orbital rings, folders, and settings after validation.")
            }
        }
    }

    @ViewBuilder
    private var detailContent: some View {
        switch model.selectedSection {
        case .general:
            generalSection
        case .shortcut:
            shortcutSection
        case .ringsAndFolders:
            RingsFoldersEditorView(model: model)
        case .widgets:
            WidgetsSettingsView(model: model)
        case .appearance:
            appearanceSection
        case .backup:
            backupSection
        case .about:
            aboutSection
        }
    }

    // MARK: - General

    private var generalSection: some View {
        Form {
            Section("Startup") {
                Toggle("Launch Orbital at Login", isOn: Binding(
                    get: { model.loginItemState.isToggleOn },
                    set: { model.setLaunchAtLogin($0) }
                ))
                Text(model.loginItemState.statusDescription)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if model.loginItemState == .requiresApproval {
                    Button("Open Login Items Settings…") {
                        model.loginItemService.openSystemSettingsLoginItems()
                    }
                }
            }

            Section("Launcher Behaviour") {
                Picker("Opening Position", selection: Binding(
                    get: { model.configuration.behavior.openingPosition },
                    set: { newVal in model.mutateConfiguration(actionName: "Change Behavior") { $0.behavior.openingPosition = newVal } }
                )) {
                    ForEach(OpeningPosition.allCases, id: \.self) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }
                .pickerStyle(.radioGroup)

                Toggle(isOn: Binding(
                    get: { model.configuration.behavior.magneticSelection },
                    set: { newVal in model.mutateConfiguration(actionName: "Change Behavior") { $0.behavior.magneticSelection = newVal } }
                )) {
                    Text("Select the nearest icon")
                    Text("Anywhere on the ring highlights the closest icon, so there are no dead zones between icons.")
                }

                Toggle(isOn: Binding(
                    get: { model.configuration.behavior.keepOpenAfterLaunch },
                    set: { newVal in model.mutateConfiguration(actionName: "Change Behavior") { $0.behavior.keepOpenAfterLaunch = newVal } }
                )) {
                    Text("Keep Orbital open after opening an item")
                    Text("The ring stays on screen after you open an app, website, or file, so you can open several in a row. Press ⎋, click outside, or press the shortcut again to close it.")
                }

                Toggle("Reset to Root page after closing", isOn: Binding(
                    get: { model.configuration.behavior.resetToRootOnDismiss },
                    set: { newVal in model.mutateConfiguration(actionName: "Change Behavior") { $0.behavior.resetToRootOnDismiss = newVal } }
                ))

                Toggle("Show item name tooltips on hover", isOn: Binding(
                    get: { model.configuration.behavior.showTooltips },
                    set: { newVal in model.mutateConfiguration(actionName: "Change Behavior") { $0.behavior.showTooltips = newVal } }
                ))

                Toggle(isOn: Binding(
                    get: { model.configuration.behavior.showShortcutDestinationsInTooltips },
                    set: { newVal in model.mutateConfiguration(actionName: "Change Behavior") { $0.behavior.showShortcutDestinationsInTooltips = newVal } }
                )) {
                    Text("Show shortcut destinations in tooltips")
                    Text("Displays the website domain or path beside a shortcut's name on hover.")
                }
                .disabled(!model.configuration.behavior.showTooltips)
            }

            Section("Using the Launcher") {
                keyHint("Type", "Search this page — the best match is selected")
                keyHint("← → ↑ ↓  ⇥", "Move the selection")
                keyHint("↩  Space", "Open the selected app, shortcut, or folder")
                keyHint("⌫", "Edit the search, or go back to the parent folder")
                keyHint("⎋", "Clear the search, or close Orbital")
                keyHint("Right-click", "Open, copy URL, show in Finder, Hide, Quit, or edit in Settings")
            }

            Section("Storage") {
                LabeledContent("Active Config File") {
                    Text(model.configStore.configFileURL.path)
                        .font(.caption.monospaced())
                        .textSelection(.enabled)
                }
            }

            if let error = model.lastErrorMessage {
                Section {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                }
            }
        }
        .formStyle(.grouped)
        .onAppear {
            model.refreshLoginItemState()
        }
    }

    private func keyHint(_ keys: String, _ meaning: String) -> some View {
        HStack(spacing: 12) {
            Text(keys)
                .font(.callout.monospaced().weight(.medium))
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(Color.secondary.opacity(0.12))
                .clipShape(RoundedRectangle(cornerRadius: 5))
                .frame(width: 120, alignment: .leading)
            Text(meaning)
                .font(.callout)
                .foregroundStyle(.secondary)
            Spacer(minLength: 0)
        }
    }

    // MARK: - Shortcut

    private var shortcutSection: some View {
        Form {
            Section("Global Launcher Shortcut") {
                Text("Press this keyboard shortcut from anywhere to open or close Orbital.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                ShortcutRecorderView(model: model)
                    .padding(.vertical, 6)
            }
        }
        .formStyle(.grouped)
    }

    // MARK: - Appearance

    private var appearance: AppearanceConfiguration { model.configuration.appearance }

    private var appearanceSection: some View {
        HStack(spacing: 0) {
            appearanceForm
                .frame(minWidth: 440)

            Divider()

            RingLivePreviewView(
                model: model,
                page: model.configuration.root,
                canNavigateBack: false,
                onNavigateIntoFolder: { _ in },
                onNavigateBack: {}
            )
            .padding(14)
            .frame(minWidth: 300, idealWidth: 360, maxWidth: 440)
        }
    }

    private var appearanceForm: some View {
        Form {
            Section("Presets") {
                HStack(spacing: 10) {
                    ForEach(LayoutPreset.allCases) { preset in
                        presetButton(preset)
                    }
                }
                .padding(.vertical, 2)
            }

            Section("Style") {
                Picker("Theme", selection: Binding(
                    get: { appearance.theme },
                    set: { v in model.mutateConfiguration(actionName: "Change Appearance") { $0.appearance.theme = v } }
                )) {
                    ForEach(ThemeMode.allCases, id: \.self) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }
                .pickerStyle(.segmented)

                Picker("Background", selection: Binding(
                    get: { appearance.backdropStyle },
                    set: { v in model.mutateConfiguration(actionName: "Change Background") { $0.appearance.backdropStyle = v } }
                )) {
                    ForEach(BackdropStyle.allCases, id: \.self) { style in
                        Text(style.displayName).tag(style)
                    }
                }
                .pickerStyle(.segmented)

                accentPicker

                HStack {
                    Text("Background Opacity")
                    Slider(
                        value: Binding(
                            get: { appearance.opacity },
                            set: { v in model.mutateConfiguration(actionName: "Change Appearance", coalescing: true) { $0.appearance.opacity = (v * 100).rounded() / 100 } }
                        ),
                        in: AppearanceConfiguration.opacityRange
                    )
                    Text("\(Int((appearance.opacity * 100).rounded()))%")
                        .font(.callout.monospacedDigit())
                        .frame(width: 44, alignment: .trailing)
                }
                .disabled(appearance.backdropStyle == .solid)

                Toggle("Show ring guides", isOn: Binding(
                    get: { appearance.showRingGuides },
                    set: { v in model.mutateConfiguration(actionName: "Change Appearance") { $0.appearance.showRingGuides = v } }
                ))
                Toggle("Show running-app indicators", isOn: Binding(
                    get: { appearance.showRunningIndicators },
                    set: { v in model.mutateConfiguration(actionName: "Change Appearance") { $0.appearance.showRunningIndicators = v } }
                ))
            }

            Section("Geometry & Layout") {
                sliderRow(
                    title: "Icon Size",
                    value: Binding(
                        get: { appearance.iconSize },
                        set: { v in model.mutateConfiguration(actionName: "Change Appearance", coalescing: true) { $0.appearance.iconSize = v.rounded() } }
                    ),
                    range: AppearanceConfiguration.iconSizeRange,
                    unit: "pt"
                )
                sliderRow(
                    title: "Minimum Item Spacing",
                    value: Binding(
                        get: { appearance.minimumItemSpacing },
                        set: { v in model.mutateConfiguration(actionName: "Change Appearance", coalescing: true) { $0.appearance.minimumItemSpacing = v.rounded() } }
                    ),
                    range: AppearanceConfiguration.minimumItemSpacingRange,
                    unit: "pt"
                )
                sliderRow(
                    title: "Ring Spacing",
                    value: Binding(
                        get: { appearance.ringSpacing },
                        set: { v in model.mutateConfiguration(actionName: "Change Appearance", coalescing: true) { $0.appearance.ringSpacing = v.rounded() } }
                    ),
                    range: AppearanceConfiguration.ringSpacingRange,
                    unit: "pt"
                )
                sliderRow(
                    title: "Starting Angle (0° = Top)",
                    value: Binding(
                        get: { AppearanceConfiguration.normalizedSliderAngle(appearance.startingAngleDegrees) },
                        set: { v in model.mutateConfiguration(actionName: "Change Appearance", coalescing: true) { $0.appearance.startingAngleDegrees = v.rounded() } }
                    ),
                    range: -180...180,
                    unit: "°"
                )
                HStack {
                    Text("Hover Scale")
                    Slider(
                        value: Binding(
                            get: { appearance.hoverScale },
                            set: { v in model.mutateConfiguration(actionName: "Change Appearance", coalescing: true) { $0.appearance.hoverScale = (v * 100).rounded() / 100 } }
                        ),
                        in: AppearanceConfiguration.hoverScaleRange
                    )
                    Text(String(format: "%.2fx", appearance.hoverScale))
                        .font(.callout.monospacedDigit())
                        .frame(width: 52, alignment: .trailing)
                }

                VStack(alignment: .leading, spacing: 4) {
                    Picker("Folder Size", selection: Binding(
                        get: { appearance.folderSizing },
                        set: { v in model.mutateConfiguration(actionName: "Change Folder Size") { $0.appearance.folderSizing = v } }
                    )) {
                        ForEach(FolderSizing.allCases) { sizing in
                            Text(sizing.displayName).tag(sizing)
                        }
                    }
                    .pickerStyle(.segmented)

                    Text(appearance.folderSizing == .matchMainRing
                         ? "Folders open at the main ring's size, with icons on the same rings. A folder with more apps than fits still grows."
                         : "Each folder is sized to its own apps, so small folders open as a smaller ring.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Section("Motion & Accessibility") {
                Toggle("Enable Animations", isOn: Binding(
                    get: { appearance.animationsEnabled },
                    set: { v in model.mutateConfiguration(actionName: "Change Appearance") { $0.appearance.animationsEnabled = v } }
                ))

                Picker("Opening Animation", selection: Binding(
                    get: { appearance.entranceStyle },
                    set: { v in model.mutateConfiguration(actionName: "Change Appearance") { $0.appearance.entranceStyle = v } }
                )) {
                    ForEach(EntranceStyle.allCases, id: \.self) { style in
                        Text(style.displayName).tag(style)
                    }
                }
                .pickerStyle(.segmented)
                .disabled(AccessibilitySupport.effectiveMotionStyle(for: appearance) != .full)

                Toggle("Reduce Motion (subtle crossfades)", isOn: Binding(
                    get: { appearance.reduceMotion },
                    set: { v in model.mutateConfiguration(actionName: "Change Appearance") { $0.appearance.reduceMotion = v } }
                ))
                .disabled(!appearance.animationsEnabled)

                LabeledContent("macOS Reduce Motion") {
                    Text(AccessibilitySupport.systemReduceMotion ? "On" : "Off")
                        .foregroundStyle(.secondary)
                }
                LabeledContent("macOS Reduce Transparency") {
                    Text(AccessibilitySupport.systemReduceTransparency ? "On (Solid background is used)" : "Off")
                        .foregroundStyle(.secondary)
                }

                Button("Reset Appearance Defaults") {
                    model.mutateConfiguration(actionName: "Reset Appearance") { $0.appearance = .default }
                }
            }
        }
        .formStyle(.grouped)
    }

    private func presetButton(_ preset: LayoutPreset) -> some View {
        let isCurrent = preset.matches(appearance)
        return Button {
            model.applyLayoutPreset(preset)
        } label: {
            VStack(spacing: 6) {
                Image(systemName: preset.symbolName)
                    .font(.system(size: 20, weight: .regular))
                Text(preset.displayName)
                    .font(.caption.weight(.medium))
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 10)
            .background(
                RoundedRectangle(cornerRadius: 8)
                    .fill(isCurrent ? appearance.accent.swiftUIColor.opacity(0.16) : Color.secondary.opacity(0.07))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8)
                    .stroke(isCurrent ? appearance.accent.swiftUIColor : Color.secondary.opacity(0.2), lineWidth: isCurrent ? 1.5 : 1)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Apply the \(preset.displayName) icon size and spacing")
        .accessibilityAddTraits(isCurrent ? .isSelected : [])
    }

    private var accentPicker: some View {
        LabeledContent("Accent Colour") {
            HStack(spacing: 6) {
                ForEach(LauncherAccent.allCases, id: \.self) { accent in
                    let isSelected = appearance.accent == accent
                    Button {
                        model.mutateConfiguration(actionName: "Change Accent Colour") { $0.appearance.accent = accent }
                    } label: {
                        ZStack {
                            if accent == .system {
                                Circle()
                                    .fill(AngularGradient(
                                        colors: [.red, .orange, .yellow, .green, .blue, .purple, .pink, .red],
                                        center: .center
                                    ))
                                    .frame(width: 18, height: 18)
                            } else {
                                Circle()
                                    .fill(accent.swiftUIColor)
                                    .frame(width: 18, height: 18)
                            }
                            Circle()
                                .stroke(Color.primary.opacity(isSelected ? 0.85 : 0), lineWidth: 2)
                                .frame(width: 24, height: 24)
                        }
                        .frame(width: 26, height: 26)
                        .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .help(accent.displayName)
                    .accessibilityLabel(accent.displayName)
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                }
            }
        }
    }

    // MARK: - Backup

    private var backupSection: some View {
        Form {
            if model.loadReport.recoveredFromCorruption {
                Section("Configuration Recovery Notice") {
                    Label(
                        model.loadReport.savedByNewerVersion
                            ? "Your configuration was saved by \(model.loadReport.newerVersionName.map { "Orbital \($0)" } ?? "a newer version of Orbital") and is left untouched; changes here aren't saved over it. Update Orbital to get it back, or use Reset or Import to replace it (a copy is kept)."
                            : "A corrupted configuration file was detected on startup and preserved for recovery.",
                        systemImage: "exclamationmark.triangle.fill"
                    )
                    .foregroundStyle(.orange)
                    if let backupPath = model.loadReport.corruptedBackupPath {
                        Text("Preserved original: \(backupPath)")
                            .font(.caption.monospaced())
                            .textSelection(.enabled)
                    }
                }
            } else if !model.loadReport.repairNotes.isEmpty {
                Section("Repaired Settings") {
                    Label("Some invalid values were fixed on startup; everything else was kept.", systemImage: "wrench.and.screwdriver.fill")
                        .foregroundStyle(.orange)
                    ForEach(Array(model.loadReport.repairNotes.enumerated()), id: \.offset) { _, note in
                        Text(note)
                            .font(.caption)
                    }
                    if let backupPath = model.loadReport.preRepairBackupPath {
                        Text("Original file kept at: \(backupPath)")
                            .font(.caption.monospaced())
                            .textSelection(.enabled)
                    }
                }
            }

            Section("Export & Import") {
                Text("Orbital stores all rings, folders, shortcut, and appearance settings in a versioned JSON file with no cloud dependencies.")
                    .font(.callout)
                    .foregroundStyle(.secondary)

                HStack(spacing: 12) {
                    Button("Export Configuration…") {
                        runExportPanel()
                    }
                    Button("Import Configuration…") {
                        runImportPanel()
                    }
                    Button("Reveal Config Folder") {
                        NSWorkspace.shared.activateFileViewerSelecting([model.configStore.configDirectory])
                    }
                }
            }

            Section("Reset") {
                Button("Reset to Starter Configuration…", role: .destructive) {
                    viewState.showResetConfirmation = true
                }
            }

            if let error = model.lastErrorMessage {
                Section {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                }
            } else if let ok = model.statusMessage {
                Section {
                    Label(ok, systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                }
            }
        }
        .formStyle(.grouped)
    }

    // MARK: - About

    private var aboutSection: some View {
        // Generated by build.sh from the repository's VERSION file (the single source of the app version).
        let version = OrbitalVersion.current

        return VStack(spacing: 16) {
            Spacer()
            Image(nsImage: NSApp.applicationIconImage ?? NSImage())
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(width: 96, height: 96)

            Text("Orbital")
                .font(.largeTitle.weight(.bold))

            Text("Version \(version)")
                .font(.callout)
                .foregroundStyle(.secondary)

            Text("Lightweight, native macOS radial application launcher.\nBuilt with AppKit, SwiftUI, and Core Animation for Apple Silicon.")
                .multilineTextAlignment(.center)
                .font(.body)
                .foregroundStyle(.secondary)
                .frame(maxWidth: 420)

            Text("No telemetry · Offline runtime (optional manual site-icon fetch) · Local JSON configuration")
                .font(.caption)
                .foregroundStyle(.tertiary)

            Spacer()
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Helpers

    @ViewBuilder
    private func sliderRow(title: String, value: Binding<Double>, range: ClosedRange<Double>, unit: String) -> some View {
        HStack {
            Text(title)
            Slider(value: value, in: range)
            Text("\(Int(value.wrappedValue)) \(unit)")
                .font(.callout.monospacedDigit())
                .frame(width: 52, alignment: .trailing)
        }
    }

    private func runExportPanel() {
        let panel = NSSavePanel()
        panel.title = "Export Orbital Configuration"
        panel.nameFieldStringValue = "orbital-config.json"
        panel.allowedContentTypes = [.json]
        if panel.runModal() == .OK, let url = panel.url {
            model.exportConfiguration(to: url)
        }
    }

    private func runImportPanel() {
        let panel = NSOpenPanel()
        panel.title = "Import Orbital Configuration"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.json]
        if panel.runModal() == .OK, let url = panel.url {
            viewState.pendingImportURL = url
        }
    }
}
