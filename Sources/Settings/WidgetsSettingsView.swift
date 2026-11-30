import SwiftUI

/// Native macOS Settings pane for configuring optional side widgets attached beside the Orbital ring.
public struct WidgetsSettingsView: View {
    @ObservedObject var model: OrbitalAppModel

    public init(model: OrbitalAppModel) {
        self.model = model
    }

    private var widgets: WidgetConfiguration { model.configuration.widgets }
    private var activeKinds: Set<WidgetKind> { Set(widgets.items.map(\.kind)) }
    private var isAtLimit: Bool { widgets.items.count >= WidgetConfiguration.maxWidgetCount }

    public var body: some View {
        HStack(spacing: 0) {
            widgetsForm
                .frame(minWidth: 430)

            Divider()

            RingLivePreviewView(
                model: model,
                page: model.configuration.root,
                canNavigateBack: false,
                onNavigateIntoFolder: { _ in },
                onNavigateBack: {}
            )
            .padding(14)
            .frame(minWidth: 320, idealWidth: 390, maxWidth: 460)
        }
    }

    private var widgetsForm: some View {
        Form {
            Section("Side Widgets") {
                Toggle(isOn: Binding(
                    get: { widgets.enabled },
                    set: { model.setWidgetsEnabled($0) }
                )) {
                    Text("Show side widgets beside the main ring")
                    Text("Optional live macOS status panel. System metrics are sampled only while the launcher is open.")
                }
            }

            Section("Layout & Style") {
                Picker("Side Placement", selection: Binding(
                    get: { widgets.placement },
                    set: { newVal in
                        model.mutateConfiguration(actionName: "Change Widget Placement") { $0.widgets.placement = newVal }
                    }
                )) {
                    ForEach(WidgetPlacement.allCases) { placement in
                        Text(placement.displayName).tag(placement)
                    }
                }

                Picker("Attachment Style", selection: Binding(
                    get: { widgets.style },
                    set: { newVal in
                        model.mutateConfiguration(actionName: "Change Widget Style") { $0.widgets.style = newVal }
                    }
                )) {
                    ForEach(WidgetPanelStyle.allCases) { style in
                        Text(style.displayName).tag(style)
                    }
                }
                .pickerStyle(.segmented)

                Picker("Panel Width", selection: Binding(
                    get: { widgets.panelWidth },
                    set: { newVal in
                        model.mutateConfiguration(actionName: "Change Widget Width") { $0.widgets.panelWidth = newVal }
                    }
                )) {
                    ForEach(WidgetPanelWidth.allCases) { width in
                        Text(width.displayName).tag(width)
                    }
                }
                .pickerStyle(.segmented)
            }
            .disabled(!widgets.enabled)

            Section {
                if widgets.items.isEmpty {
                    Text("No widgets selected. Add one or more macOS widgets from the catalogue below.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .padding(.vertical, 4)
                } else {
                    ForEach(Array(widgets.items.enumerated()), id: \.element.id) { index, item in
                        activeWidgetRow(item: item, index: index, total: widgets.items.count)
                    }
                }
            } header: {
                HStack {
                    Text("Active Widgets (\(widgets.items.count)/\(WidgetConfiguration.maxWidgetCount))")
                    Spacer()
                    Button("Restore Default Widgets") {
                        model.resetWidgetsToStarterSet()
                    }
                    .buttonStyle(.link)
                    .font(.caption)
                    .disabled(widgets.items.map(\.kind) == WidgetConfiguration.starterItems.map(\.kind))
                }
            }
            .disabled(!widgets.enabled)

            Section {
                ForEach(WidgetKind.allCases) { kind in
                    catalogRow(for: kind)
                }
            } header: {
                Text("Available macOS Widgets")
            } footer: {
                if isAtLimit {
                    Text("The panel holds up to \(WidgetConfiguration.maxWidgetCount) widgets. Remove one to add another.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .disabled(!widgets.enabled)

            if let error = model.lastErrorMessage {
                Section {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                }
            }
        }
        .formStyle(.grouped)
    }

    private func activeWidgetRow(item: WidgetItem, index: Int, total: Int) -> some View {
        HStack(spacing: 10) {
            Image(systemName: item.kind.symbolName)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(model.configuration.appearance.accent.swiftUIColor)
                .frame(width: 24, height: 24)
                .background(model.configuration.appearance.accent.swiftUIColor.opacity(0.12))
                .clipShape(RoundedRectangle(cornerRadius: 6))

            VStack(alignment: .leading, spacing: 2) {
                Text(item.kind.displayName)
                    .font(.callout.weight(.medium))
                Text(item.kind.description)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 8)

            HStack(spacing: 2) {
                Button {
                    model.moveWidget(id: item.id, by: -1)
                } label: {
                    Image(systemName: "chevron.up")
                        .frame(width: 20, height: 20)
                }
                .buttonStyle(.borderless)
                .disabled(index == 0)
                .help("Move up")

                Button {
                    model.moveWidget(id: item.id, by: 1)
                } label: {
                    Image(systemName: "chevron.down")
                        .frame(width: 20, height: 20)
                }
                .buttonStyle(.borderless)
                .disabled(index == total - 1)
                .help("Move down")

                Button {
                    model.removeWidget(id: item.id)
                } label: {
                    Image(systemName: "minus.circle.fill")
                        .foregroundStyle(.secondary)
                        .frame(width: 22, height: 22)
                }
                .buttonStyle(.borderless)
                .help("Remove \(item.kind.displayName)")
            }
        }
        .padding(.vertical, 2)
    }

    private func catalogRow(for kind: WidgetKind) -> some View {
        let isAdded = activeKinds.contains(kind)
        return HStack(spacing: 10) {
            Image(systemName: kind.symbolName)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: 24, height: 24)

            VStack(alignment: .leading, spacing: 2) {
                Text(kind.displayName)
                    .font(.callout.weight(.medium))
                Text(kind.description)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 8)

            if isAdded {
                Label("Added", systemImage: "checkmark.circle.fill")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                    .labelStyle(.titleAndIcon)
            } else {
                Button {
                    model.addWidget(kind)
                } label: {
                    Label("Add", systemImage: "plus")
                        .font(.caption.weight(.medium))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(isAtLimit)
            }
        }
        .padding(.vertical, 2)
    }
}
