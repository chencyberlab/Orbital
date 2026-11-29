import AppKit
import SwiftUI

@MainActor
private final class ApplicationPickerState: ObservableObject {
    @Published var searchText = ""
    @Published var discoveredApps: [DiscoveredApplication] = []
    @Published var isLoading = true
}

/// Searchable native macOS application picker discovering installed apps on demand
/// plus an NSOpenPanel option for choosing applications from any arbitrary location.
public struct ApplicationPickerView: View {
    let applicationService: ApplicationService
    let iconCache: IconCache
    let onSelect: (DiscoveredApplication) -> Void
    let onCancel: () -> Void

    @StateObject private var viewState = ApplicationPickerState()

    public init(
        applicationService: ApplicationService,
        iconCache: IconCache,
        onSelect: @escaping (DiscoveredApplication) -> Void,
        onCancel: @escaping () -> Void
    ) {
        self.applicationService = applicationService
        self.iconCache = iconCache
        self.onSelect = onSelect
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

    public var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Text("Add Application")
                    .font(.headline)
                Spacer()
                Button {
                    Task { await reloadApplications() }
                } label: {
                    Label("Refresh", systemImage: "arrow.clockwise")
                }
                .disabled(viewState.isLoading)

                Button("Browse…") {
                    if let chosen = applicationService.chooseApplicationViaPanel() {
                        onSelect(chosen)
                    }
                }
            }
            .padding()

            HStack {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                TextField("Search applications…", text: $viewState.searchText)
                    .textFieldStyle(.plain)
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
                    Button {
                        onSelect(app)
                    } label: {
                        HStack(spacing: 10) {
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
                            Image(systemName: "plus.circle")
                                .foregroundStyle(.secondary)
                        }
                        .contentShape(Rectangle())
                        .padding(.vertical, 2)
                    }
                    .buttonStyle(.plain)
                }
            }

            Divider()

            HStack {
                Text("\(filteredApps.count) applications")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Cancel") {
                    onCancel()
                }
                .keyboardShortcut(.cancelAction)
            }
            .padding(12)
        }
        .frame(width: 500, height: 460)
        .task {
            await reloadApplications()
        }
    }

    private func reloadApplications() async {
        viewState.isLoading = true
        viewState.discoveredApps = await applicationService.discoverApplications()
        viewState.isLoading = false
    }
}
