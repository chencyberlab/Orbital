import AppKit
import SwiftUI

@MainActor
private final class ApplicationPickerState: ObservableObject {
    @Published var searchText = ""
    @Published var discoveredApps: [DiscoveredApplication] = []
    @Published var isLoading = true
    @Published var selectedPaths: [String] = []
}

/// Searchable application picker with multi-select.
///
/// Click apps to select several, then Add. Apps already on this page show an "Added" badge.
/// Discovery results are cached by the model, so reopening the picker is instant (Refresh rescans).
public struct ApplicationPickerView: View {
    let iconCache: IconCache
    let existingPaths: Set<String>
    let loadApplications: (_ refresh: Bool) async -> [DiscoveredApplication]
    let browseForApplication: () -> DiscoveredApplication?
    let onAdd: ([DiscoveredApplication]) -> Void
    let onCancel: () -> Void

    @StateObject private var viewState = ApplicationPickerState()

    public init(
        iconCache: IconCache,
        existingPaths: Set<String>,
        loadApplications: @escaping (_ refresh: Bool) async -> [DiscoveredApplication],
        browseForApplication: @escaping () -> DiscoveredApplication?,
        onAdd: @escaping ([DiscoveredApplication]) -> Void,
        onCancel: @escaping () -> Void
    ) {
        self.iconCache = iconCache
        self.existingPaths = existingPaths
        self.loadApplications = loadApplications
        self.browseForApplication = browseForApplication
        self.onAdd = onAdd
        self.onCancel = onCancel
    }

    private var filteredApps: [DiscoveredApplication] {
        let query = viewState.searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return viewState.discoveredApps }
        return viewState.discoveredApps.filter { app in
            app.name.localizedCaseInsensitiveContains(query)
                || (app.bundleIdentifier?.localizedCaseInsensitiveContains(query) ?? false)
                || app.path.localizedCaseInsensitiveContains(query)
        }
    }

    private var selectedApps: [DiscoveredApplication] {
        let byPath = Dictionary(viewState.discoveredApps.map { ($0.path, $0) }, uniquingKeysWith: { first, _ in first })
        return viewState.selectedPaths.compactMap { byPath[$0] }
    }

    private func isAlreadyAdded(_ app: DiscoveredApplication) -> Bool {
        existingPaths.contains(URL(fileURLWithPath: app.path).standardizedFileURL.path)
    }

    public var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Add Applications")
                        .font(.headline)
                    Text("Click to select one or more apps.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button {
                    Task { await reload(refresh: true) }
                } label: {
                    Label("Refresh", systemImage: "arrow.clockwise")
                }
                .disabled(viewState.isLoading)
                .help("Rescan application folders")

                Button("Browse…") {
                    if let chosen = browseForApplication() {
                        onAdd([chosen])
                    }
                }
                .help("Choose an app from any folder")
            }
            .padding()

            HStack {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                TextField("Search applications…", text: $viewState.searchText)
                    .textFieldStyle(.plain)
                    .onSubmit(addSelection)
                if !viewState.searchText.isEmpty {
                    Button {
                        viewState.searchText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(8)
            .background(Color(nsColor: .controlBackgroundColor))
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .padding(.horizontal)
            .padding(.bottom, 10)

            Divider()

            if viewState.isLoading {
                VStack(spacing: 10) {
                    ProgressView()
                    Text("Discovering applications…")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if filteredApps.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "app.dashed")
                        .font(.system(size: 32))
                        .foregroundStyle(.secondary)
                    Text("No matching applications")
                        .font(.headline)
                    Text("Try another search term or click Browse… to pick any .app bundle.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(filteredApps) { app in
                    row(for: app)
                }
            }

            Divider()

            HStack {
                Text(footerText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Cancel", action: onCancel)
                    .keyboardShortcut(.cancelAction)
                Button(addButtonTitle, action: addSelection)
                    .keyboardShortcut(.defaultAction)
                    .disabled(viewState.selectedPaths.isEmpty)
            }
            .padding(12)
        }
        .frame(width: 520, height: 500)
        .task {
            await reload(refresh: false)
        }
    }

    @ViewBuilder
    private func row(for app: DiscoveredApplication) -> some View {
        let added = isAlreadyAdded(app)
        let selected = viewState.selectedPaths.contains(app.path)
        Button {
            toggle(app)
        } label: {
            HStack(spacing: 10) {
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 15))
                    .foregroundStyle(selected ? Color.accentColor : Color.secondary.opacity(0.6))
                    .frame(width: 18)

                Image(nsImage: iconCache.icon(for: app.toReference()))
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 28, height: 28)

                VStack(alignment: .leading, spacing: 2) {
                    Text(app.name)
                        .font(.body)
                    Text(app.path)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer()
                if added {
                    Text("Added")
                        .font(.caption2.weight(.medium))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.secondary.opacity(0.15))
                        .foregroundStyle(.secondary)
                        .clipShape(Capsule())
                        .help("Already on this page")
                }
            }
            .contentShape(Rectangle())
            .padding(.vertical, 2)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var footerText: String {
        let count = viewState.selectedPaths.count
        if count > 0 {
            return "\(count) selected"
        }
        return "\(filteredApps.count) applications"
    }

    private var addButtonTitle: String {
        let count = viewState.selectedPaths.count
        return count > 1 ? "Add \(count) Apps" : "Add"
    }

    private func toggle(_ app: DiscoveredApplication) {
        if let index = viewState.selectedPaths.firstIndex(of: app.path) {
            viewState.selectedPaths.remove(at: index)
        } else {
            viewState.selectedPaths.append(app.path)
        }
    }

    private func addSelection() {
        let apps = selectedApps
        guard !apps.isEmpty else { return }
        onAdd(apps)
    }

    private func reload(refresh: Bool) async {
        viewState.isLoading = true
        viewState.discoveredApps = await loadApplications(refresh)
        viewState.isLoading = false
    }
}
