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
            }

            Section("Launcher Behaviour") {
                Picker("Opening Position", selection: Binding(
                    get: { model.configuration.behavior.openingPosition },
                    set: { newVal in model.mutateConfiguration { $0.behavior.openingPosition = newVal } }
                )) {
                    ForEach(OpeningPosition.allCases, id: \.self) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }
                .pickerStyle(.radioGroup)

                Toggle("Reset to Root page after closing", isOn: Binding(
                    get: { model.configuration.behavior.resetToRootOnDismiss },
                    set: { newVal in model.mutateConfiguration { $0.behavior.resetToRootOnDismiss = newVal } }
                ))

                Toggle("Show application name tooltips on hover", isOn: Binding(
                    get: { model.configuration.behavior.showTooltips },
                    set: { newVal in model.mutateConfiguration { $0.behavior.showTooltips = newVal } }
                ))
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

    private var appearanceSection: some View {
        Form {
            Section("Geometry & Layout") {
                sliderRow(
                    title: "Icon Size",
                    value: Binding(
                        get: { model.configuration.appearance.iconSize },
                        set: { v in model.mutateConfiguration { $0.appearance.iconSize = v.rounded() } }
                    ),
                    range: AppearanceConfiguration.iconSizeRange,
                    unit: "pt"
                )
                sliderRow(
                    title: "Minimum Item Spacing",
                    value: Binding(
                        get: { model.configuration.appearance.minimumItemSpacing },
                        set: { v in model.mutateConfiguration { $0.appearance.minimumItemSpacing = v.rounded() } }
                    ),
                    range: AppearanceConfiguration.minimumItemSpacingRange,
                    unit: "pt"
                )
                sliderRow(
                    title: "Ring Spacing",
                    value: Binding(
                        get: { model.configuration.appearance.ringSpacing },
                        set: { v in model.mutateConfiguration { $0.appearance.ringSpacing = v.rounded() } }
                    ),
                    range: AppearanceConfiguration.ringSpacingRange,
                    unit: "pt"
                )
                sliderRow(
                    title: "Starting Angle (0° = Top)",
                    value: Binding(
                        get: { model.configuration.appearance.startingAngleDegrees },
                        set: { v in model.mutateConfiguration { $0.appearance.startingAngleDegrees = v.rounded() } }
                    ),
                    range: -180...180,
                    unit: "°"
                )
            }

            Section("Surface & Theme") {
                Picker("Appearance", selection: Binding(
                    get: { model.configuration.appearance.theme },
                    set: { v in model.mutateConfiguration { $0.appearance.theme = v } }
                )) {
                    ForEach(ThemeMode.allCases, id: \.self) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }
                .pickerStyle(.segmented)

                HStack {
                    Text("Backdrop Opacity")
                    Slider(
                        value: Binding(
                            get: { model.configuration.appearance.opacity },
                            set: { v in model.mutateConfiguration { $0.appearance.opacity = (v * 100).rounded() / 100 } }
                        ),
                        in: AppearanceConfiguration.opacityRange
                    )
                    Text("\(Int((model.configuration.appearance.opacity * 100).rounded()))%")
                        .font(.callout.monospacedDigit())
                        .frame(width: 44, alignment: .trailing)
                }

                HStack {
                    Text("Hover Scale")
                    Slider(
                        value: Binding(
                            get: { model.configuration.appearance.hoverScale },
                            set: { v in model.mutateConfiguration { $0.appearance.hoverScale = (v * 100).rounded() / 100 } }
                        ),
                        in: AppearanceConfiguration.hoverScaleRange
                    )
                    Text(String(format: "%.2fx", model.configuration.appearance.hoverScale))
                        .font(.callout.monospacedDigit())
                        .frame(width: 48, alignment: .trailing)
                }
            }

            Section("Motion & Accessibility") {
                Toggle("Enable Animations", isOn: Binding(
                    get: { model.configuration.appearance.animationsEnabled },
                    set: { v in model.mutateConfiguration { $0.appearance.animationsEnabled = v } }
                ))

                Toggle("Reduce Motion (subtle crossfades)", isOn: Binding(
                    get: { model.configuration.appearance.reduceMotion },
                    set: { v in model.mutateConfiguration { $0.appearance.reduceMotion = v } }
                ))
                .disabled(!model.configuration.appearance.animationsEnabled)

                LabeledContent("macOS Reduce Motion") {
                    Text(AccessibilitySupport.systemReduceMotion ? "On" : "Off")
                        .foregroundStyle(.secondary)
                }
                LabeledContent("macOS Reduce Transparency") {
                    Text(AccessibilitySupport.systemReduceTransparency ? "On" : "Off")
                        .foregroundStyle(.secondary)
                }

                Button("Reset Appearance Defaults") {
                    model.mutateConfiguration { $0.appearance = .default }
                }
            }
        }
        .formStyle(.grouped)
    }

    // MARK: - Backup

    private var backupSection: some View {
        Form {
            if model.loadReport.recoveredFromCorruption {
                Section("Configuration Recovery Notice") {
                    Label("A corrupted configuration file was detected on startup and preserved for recovery.", systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    if let backupPath = model.loadReport.corruptedBackupPath {
                        Text("Preserved original: \(backupPath)")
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
        let info = Bundle.main.infoDictionary ?? [:]
        let version = (info["CFBundleShortVersionString"] as? String) ?? "1.0.0"
        let build = (info["CFBundleVersion"] as? String) ?? "1"

        return VStack(spacing: 16) {
            Spacer()
            Image(nsImage: NSApp.applicationIconImage ?? NSImage())
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(width: 96, height: 96)

            Text("Orbital")
                .font(.largeTitle.weight(.bold))

            Text("Version \(version) (Build \(build))")
                .font(.callout)
                .foregroundStyle(.secondary)

            Text("Lightweight, native macOS radial application launcher.\nBuilt with AppKit, SwiftUI, and Core Animation for Apple Silicon.")
                .multilineTextAlignment(.center)
                .font(.body)
                .foregroundStyle(.secondary)
                .frame(maxWidth: 420)

            Text("No telemetry · No network dependency · Local JSON configuration")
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
