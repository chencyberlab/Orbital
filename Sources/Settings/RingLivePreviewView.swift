import AppKit
import SwiftUI

@MainActor
private final class RingLivePreviewState: ObservableObject {
    @Published var hoveredItemID: UUID?
    @Published var previewNotice: String?

    /// Live telemetry lives in its own observable (deliberately NOT `@Published` here) so a sample only
    /// re-renders the widget rows, not the whole preview (ring layout, icons, running-app scan).
    let telemetryFeed = PreviewTelemetryFeed()

    private let telemetryService = SystemWidgetTelemetryService()

    func syncMonitoring(isVisible: Bool, widgets: WidgetConfiguration) {
        guard isVisible, widgets.isEffectivelyVisible else {
            telemetryService.stopMonitoring()
            return
        }
        let kinds = Set(widgets.items.map(\.kind))
        if telemetryService.isMonitoring {
            telemetryService.updateMonitoredKinds(kinds)
        } else {
            telemetryService.prewarm(for: kinds)
            telemetryService.startMonitoring(for: kinds, interval: .milliseconds(1500)) { [weak feed = telemetryFeed] snap in
                feed?.snapshot = snap
            }
        }
    }

    func stop() {
        telemetryService.stopMonitoring()
    }
}

@MainActor
private final class PreviewTelemetryFeed: ObservableObject {
    @Published var snapshot: SystemTelemetrySnapshot = .placeholder
}

/// Renders the live widget rows inside the preview wing; the only view that observes telemetry ticks.
private struct PreviewWidgetRowsLayer: View {
    @ObservedObject var feed: PreviewTelemetryFeed
    let rows: [WidgetRowLayout]
    let isDark: Bool
    let accent: Color

    var body: some View {
        ForEach(rows) { row in
            PreviewWidgetRowView(kind: row.item.kind, snapshot: feed.snapshot, isDark: isDark, accent: accent)
                .frame(width: row.frame.width, height: row.frame.height)
                .position(x: row.frame.midX, y: row.frame.midY)
        }
    }
}

/// Live animated radial preview backed directly by `RingLayoutEngine` and `WidgetWingLayout`.
/// Allows navigating into folders in the editor, but NEVER launches real applications.
public struct RingLivePreviewView: View {
    @ObservedObject var model: OrbitalAppModel
    let page: OrbitalPage
    let canNavigateBack: Bool
    let onNavigateIntoFolder: (UUID) -> Void
    let onNavigateBack: () -> Void

    @StateObject private var viewState = RingLivePreviewState()

    public init(
        model: OrbitalAppModel,
        page: OrbitalPage,
        canNavigateBack: Bool,
        onNavigateIntoFolder: @escaping (UUID) -> Void,
        onNavigateBack: @escaping () -> Void
    ) {
        self.model = model
        self.page = page
        self.canNavigateBack = canNavigateBack
        self.onNavigateIntoFolder = onNavigateIntoFolder
        self.onNavigateBack = onNavigateBack
    }

    public var body: some View {
        let widgets = model.configuration.widgets
        // Size the ring exactly as the launcher does (room reserved for the side panel).
        let displayBounds = WidgetWingLayout.ringBounds(
            forScreenVisibleFrame: NSScreen.main?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900),
            widgets: widgets
        )
        let previewSide: WidgetHorizontalSide = (widgets.placement == .left) ? .left : .right
        let layout = model.layoutEngine.layout(
            page: page,
            inRoot: model.configuration.root,
            appearance: model.configuration.appearance,
            availableBounds: displayBounds
        )
        let wingLayout = WidgetWingLayout.compute(ringLayout: layout, widgets: widgets, side: previewSide)
        let composedSize = wingLayout?.composedSize ?? layout.panelSize
        let discOrigin = wingLayout?.discOrigin ?? .zero
        let discCenter = wingLayout?.discCenter ?? layout.center

        let motion = AccessibilitySupport.effectiveMotionStyle(for: model.configuration.appearance)
        let previewAnimation: Animation? = {
            switch motion {
            case .full: return .spring(response: 0.23, dampingFraction: 0.86)
            case .reduced: return .easeOut(duration: 0.12)
            case .disabled: return nil
            }
        }()

        VStack(spacing: 10) {
            HStack(spacing: 8) {
                Label("Live Preview — \(page.name)", systemImage: "eye")
                    .font(.headline)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 4)
                Text("Preview only")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Color.secondary.opacity(0.12))
                    .clipShape(Capsule())
                    .fixedSize()
            }

            GeometryReader { geo in
                let availW = max(100, geo.size.width - 24)
                let availH = max(100, geo.size.height - 24)
                let fitScale = min(
                    1.0,
                    min(availW / max(1, composedSize.width), availH / max(1, composedSize.height))
                )
                let scaledW = composedSize.width * fitScale
                let scaledH = composedSize.height * fitScale

                let holeRadius: CGFloat = {
                    let centerR = layout.centerControlFrame.width * 0.5
                    if let firstRing = layout.rings.first {
                        let maxSafe = max(centerR * 0.85, firstRing.innerBoundRadius - 8)
                        return min(maxSafe, centerR + 12)
                    }
                    return centerR + 6
                }()

                ZStack {
                    RoundedRectangle(cornerRadius: 14)
                        .fill(previewCanvasBackground)

                    ZStack(alignment: .topLeading) {
                        // Surface backdrop: unified ring + wing silhouette when widgets are active, else donut circle
                        if let wing = wingLayout {
                            WingPathShape(wing: wing, kind: .donut(holeRadius: holeRadius))
                                .fill(discFillColor, style: FillStyle(eoFill: true))
                                .overlay(
                                    WingPathShape(wing: wing, kind: .donut(holeRadius: holeRadius))
                                        .fill(tintOverlayColor, style: FillStyle(eoFill: true))
                                )
                                .shadow(color: .black.opacity(0.22), radius: 14, y: 4)

                            // Same subtle hairline rim as the ring-only look.
                            WingPathShape(wing: wing, kind: .outer(inset: 0.5))
                                .stroke(discStrokeColor, lineWidth: 1)

                            Circle()
                                .stroke(discStrokeColor, lineWidth: 1)
                                .frame(width: holeRadius * 2, height: holeRadius * 2)
                                .position(discCenter)
                        } else {
                            DonutRingShape(holeRadius: holeRadius)
                                .fill(discFillColor, style: FillStyle(eoFill: true))
                                .overlay(
                                    DonutRingShape(holeRadius: holeRadius)
                                        .fill(tintOverlayColor, style: FillStyle(eoFill: true))
                                )
                                .overlay(
                                    Circle()
                                        .stroke(discStrokeColor, lineWidth: 1)
                                )
                                .overlay(
                                    Circle()
                                        .stroke(discStrokeColor, lineWidth: 1)
                                        .frame(width: holeRadius * 2, height: holeRadius * 2)
                                )
                                .shadow(color: .black.opacity(0.22), radius: 14, y: 4)
                                .frame(width: layout.outerDiscRadius * 2, height: layout.outerDiscRadius * 2)
                                .position(discCenter)
                        }

                        // Concentric ring guide circles
                        if model.configuration.appearance.showRingGuides {
                            ForEach(layout.rings) { ring in
                                Circle()
                                    .stroke(discStrokeColor.opacity(0.65), lineWidth: 1)
                                    .frame(width: ring.radius * 2, height: ring.radius * 2)
                                    .position(discCenter)
                            }
                        }

                        // Center back button (shown only inside virtual folders; Root keeps an open center hole)
                        if canNavigateBack {
                            Button {
                                onNavigateBack()
                            } label: {
                                ZStack {
                                    Circle()
                                        .fill(centerFillColor)
                                        .overlay(Circle().stroke(discStrokeColor, lineWidth: 1))
                                    Image(systemName: "chevron.backward")
                                        .font(.system(size: max(13, layout.centerControlFrame.width * 0.34), weight: .semibold))
                                        .foregroundStyle(isDarkPreview ? .white : .primary)
                                }
                            }
                            .buttonStyle(.plain)
                            .frame(width: layout.centerControlFrame.width, height: layout.centerControlFrame.height)
                            .position(discCenter)
                            .help("Back to parent page")
                        }

                        // Ring items with smooth animated repositioning
                        let runningSnapshot = model.applicationService.runningApplicationsSnapshot()
                        ForEach(layout.rings) { ring in
                            ForEach(ring.items) { itemLayout in
                                let isHovered = viewState.hoveredItemID == itemLayout.itemID
                                let scale = (isHovered && motion == .full) ? CGFloat(model.configuration.appearance.hoverScale) : 1.0
                                let icon = model.iconCache.icon(for: itemLayout.item)
                                let isRunning: Bool = {
                                    if model.configuration.appearance.showRunningIndicators,
                                       case .application(let ref) = itemLayout.item.kind {
                                        return runningSnapshot.isRunning(ref)
                                    }
                                    return false
                                }()
                                let dotSize = max(4.0, min(5.5, itemLayout.iconFrame.height * 0.095))
                                let itemPos = CGPoint(
                                    x: discOrigin.x + itemLayout.center.x,
                                    y: discOrigin.y + itemLayout.center.y
                                )

                                Button {
                                    handlePreviewItemClick(itemLayout.item)
                                } label: {
                                    ZStack {
                                        if isHovered {
                                            Circle()
                                                .fill(Color(nsColor: LauncherPalette.hoverFill(accent: accentNSColor, isDark: isDarkPreview)))
                                                .overlay(
                                                    Circle().stroke(Color(nsColor: LauncherPalette.hoverBorder(accent: accentNSColor, isDark: isDarkPreview)), lineWidth: 1)
                                                )
                                                .frame(width: itemLayout.hitFrame.width, height: itemLayout.hitFrame.height)
                                        }
                                        Image(nsImage: icon)
                                            .resizable()
                                            .aspectRatio(contentMode: .fit)
                                            .frame(width: itemLayout.iconFrame.width, height: itemLayout.iconFrame.height)

                                        if isRunning {
                                            Circle()
                                                .fill(isDarkPreview ? Color.white.opacity(0.92) : Color(white: 0.14).opacity(0.85))
                                                .frame(width: dotSize, height: dotSize)
                                                .offset(y: itemLayout.iconFrame.height * 0.5 + 2.0 + dotSize * 0.5)
                                        }
                                    }
                                    .scaleEffect(scale)
                                }
                                .buttonStyle(.plain)
                                .frame(width: itemLayout.hitFrame.width, height: itemLayout.hitFrame.height)
                                .position(itemPos)
                                .onHover { inside in
                                    withAnimation(motion == .disabled ? nil : .easeOut(duration: 0.10)) {
                                        viewState.hoveredItemID = inside ? itemLayout.itemID : (viewState.hoveredItemID == itemLayout.itemID ? nil : viewState.hoveredItemID)
                                    }
                                }
                                .help(previewHelpText(for: itemLayout.item))
                            }
                        }

                        // Live side widgets inside the wing
                        if let wing = wingLayout {
                            PreviewWidgetRowsLayer(
                                feed: viewState.telemetryFeed,
                                rows: wing.rows,
                                isDark: isDarkPreview,
                                accent: Color(nsColor: accentNSColor)
                            )
                        }
                    }
                    .frame(width: composedSize.width, height: composedSize.height)
                    .scaleEffect(fitScale)
                    .frame(width: scaledW, height: scaledH)
                    .animation(previewAnimation, value: layout)
                    .animation(previewAnimation, value: wingLayout)
                }
                .frame(width: geo.size.width, height: geo.size.height)
                .clipShape(RoundedRectangle(cornerRadius: 14))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            // Status & validation feedback below preview
            if let warning = layout.fitStatus.message {
                HStack(spacing: 6) {
                    Image(systemName: layout.fitStatus == .fits ? "checkmark.circle" : "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    Text(warning)
                        .font(.caption)
                        .foregroundStyle(.primary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.orange.opacity(0.14))
                .clipShape(RoundedRectangle(cornerRadius: 8))
            } else if let notice = viewState.previewNotice {
                Text(notice)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            } else {
                let widgetSuffix = wingLayout != nil
                    ? " · \(widgets.items.count) widget\(widgets.items.count == 1 ? "" : "s")"
                    : ""
                Text("\(layout.rings.count) ring\(layout.rings.count == 1 ? "" : "s") · \(page.directItemCount) item\(page.directItemCount == 1 ? "" : "s")\(widgetSuffix) · \(Int(composedSize.width))×\(Int(composedSize.height)) pt")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .onAppear {
            viewState.syncMonitoring(isVisible: true, widgets: model.configuration.widgets)
        }
        .onDisappear {
            viewState.stop()
        }
        .onChange(of: model.configuration.widgets) { _, updated in
            viewState.syncMonitoring(isVisible: true, widgets: updated)
        }
    }

    private func handlePreviewItemClick(_ item: OrbitalItem) {
        switch item.kind {
        case .folder(let folderPage):
            viewState.previewNotice = nil
            onNavigateIntoFolder(folderPage.id)
        case .application(let app):
            showTransientNotice("Preview only: “\(app.name)” is not launched from Settings.")
        case .shortcut(let shortcut):
            showTransientNotice("Preview only: “\(shortcut.name)” is not opened from Settings.")
        }
    }

    private func previewHelpText(for item: OrbitalItem) -> String {
        if case .shortcut(let shortcut) = item.kind,
           model.configuration.behavior.showShortcutDestinationsInTooltips {
            return "\(shortcut.name) · \(shortcut.compactDestination())"
        }
        return item.displayName
    }

    private func showTransientNotice(_ message: String) {
        viewState.previewNotice = message
    }

    private var isDarkPreview: Bool {
        switch model.configuration.appearance.theme {
        case .dark: return true
        case .light: return false
        case .adaptive:
            return NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        }
    }

    private var previewCanvasBackground: Color {
        isDarkPreview ? Color(white: 0.10) : Color(white: 0.90)
    }

    private var accentNSColor: NSColor {
        model.configuration.appearance.accent.nsColor
    }

    private var isSolidBackdrop: Bool {
        AccessibilitySupport.systemReduceTransparency || model.configuration.appearance.backdropStyle == .solid
    }

    private var discFillColor: Color {
        if isSolidBackdrop {
            return Color(nsColor: LauncherPalette.solidSurface(isDark: isDarkPreview))
        }
        let alpha = model.configuration.appearance.opacity
        return isDarkPreview
            ? Color(white: 0.18).opacity(alpha)
            : Color(white: 0.97).opacity(alpha)
    }

    private var tintOverlayColor: Color {
        guard !isSolidBackdrop, model.configuration.appearance.backdropStyle == .tinted else { return .clear }
        return Color(nsColor: LauncherPalette.tintOverlay(accent: accentNSColor, isDark: isDarkPreview))
    }

    private var discStrokeColor: Color {
        isDarkPreview ? Color.white.opacity(0.20) : Color.black.opacity(0.14)
    }

    private var centerFillColor: Color {
        isDarkPreview ? Color.white.opacity(0.14) : Color.black.opacity(0.08)
    }
}

// MARK: - SwiftUI Preview Widget Rows

private struct PreviewWidgetRowView: View {
    let kind: WidgetKind
    let snapshot: SystemTelemetrySnapshot
    let isDark: Bool
    let accent: Color

    private var primaryColor: Color { isDark ? Color.white.opacity(0.95) : Color.primary }
    private var secondaryColor: Color { isDark ? Color.white.opacity(0.66) : Color.secondary }
    private var trackColor: Color { isDark ? Color.white.opacity(0.14) : Color.black.opacity(0.10) }

    var body: some View {
        switch kind {
        case .battery:
            batteryRow
        case .system:
            let cpu = WidgetTelemetryFormatter.cpuFraction(snapshot.cpu)
            let ram = snapshot.memory.usedFraction
            metricWithUsageBars(
                symbol: "cpu",
                title: "System",
                subtitle: "CPU \(Int((cpu * 100).rounded()))% · RAM \(Int(snapshot.memory.usagePercent.rounded()))%",
                bars: [(cpu, cpuUsageColor(cpu)), (ram, capacityUsageColor(ram))]
            )
        case .cpu:
            let cpu = WidgetTelemetryFormatter.cpuFraction(snapshot.cpu)
            metricWithUsageBars(
                symbol: "gauge.with.dots.needle.67percent",
                title: "CPU",
                subtitle: "\(Int((cpu * 100).rounded()))% · Load \(String(format: "%.2f", snapshot.cpu.loadAverage1m)) · \(snapshot.cpu.activeCores)c",
                bars: [(cpu, cpuUsageColor(cpu))]
            )
        case .storage:
            let free = WidgetTelemetryFormatter.formatByteCapacity(snapshot.storage.freeBytes)
            let total = WidgetTelemetryFormatter.formatByteCapacity(snapshot.storage.totalBytes)
            metricWithBar(
                symbol: "internaldrive",
                title: "Storage",
                subtitle: "\(free) free of \(total)",
                fraction: snapshot.storage.usedFraction
            )
        case .memory:
            let used = WidgetTelemetryFormatter.formatMemoryBytes(snapshot.memory.usedBytes)
            let total = WidgetTelemetryFormatter.formatMemoryBytes(snapshot.memory.totalBytes)
            metricWithBar(
                symbol: "memorychip",
                title: "Memory",
                subtitle: "\(used) / \(total) · \(Int(snapshot.memory.usagePercent.rounded()))%",
                fraction: snapshot.memory.usedFraction
            )
        case .network:
            let net = snapshot.network
            let sub: String = {
                if !net.isConnected { return "Offline" }
                if let d = net.downloadBytesPerSec, let u = net.uploadBytesPerSec {
                    return "↓ \(WidgetTelemetryFormatter.formatNetworkSpeed(d)) · ↑ \(WidgetTelemetryFormatter.formatNetworkSpeed(u))"
                }
                return "Connected · Measuring…"
            }()
            let measured = net.isConnected && net.downloadBytesPerSec != nil && net.uploadBytesPerSec != nil
            metricWithTrafficArrows(
                symbol: net.interfaceKind.symbolName,
                title: net.isConnected ? net.interfaceKind.displayName : "Network",
                subtitle: sub,
                downActivity: measured ? WidgetTelemetryFormatter.networkActivityLevel(bytesPerSecond: net.downloadBytesPerSec) : 0,
                upActivity: measured ? WidgetTelemetryFormatter.networkActivityLevel(bytesPerSecond: net.uploadBytesPerSec) : 0
            )
        case .audio:
            let audio = snapshot.audio
            let sub = !audio.isAvailable
                ? "No Output Device"
                : (audio.isMuted ? "Muted · \(audio.deviceName)" : "\(audio.percentage)% · \(audio.deviceName)")
            metricWithBar(
                symbol: audio.symbolName,
                title: "Sound",
                subtitle: sub,
                fraction: Double(audio.volume),
                barTint: audio.isMuted ? .gray : accent
            )
        case .clock:
            HStack(spacing: 10) {
                Image(systemName: "clock")
                    .font(.system(size: 18))
                    .foregroundStyle(primaryColor.opacity(0.86))
                    .frame(width: 28)
                VStack(alignment: .leading, spacing: 1) {
                    Text(snapshot.timestamp, style: .time)
                        .font(.system(size: 15.5, weight: .semibold).monospacedDigit())
                        .foregroundStyle(primaryColor)
                    Text(snapshot.timestamp.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day()))
                        .font(.system(size: 11.5))
                        .foregroundStyle(secondaryColor)
                }
                Spacer(minLength: 0)
            }
        case .uptime:
            let up = snapshot.uptime
            HStack(spacing: 10) {
                Image(systemName: "bolt.heart")
                    .font(.system(size: 18))
                    .foregroundStyle(primaryColor.opacity(0.86))
                    .frame(width: 28)
                VStack(alignment: .leading, spacing: 1) {
                    Text("System Status")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(primaryColor)
                    Text("Up \(WidgetTelemetryFormatter.formatUptime(up.uptimeSeconds)) · \(up.runningAppCount) apps")
                        .font(.system(size: 11.5).monospacedDigit())
                        .foregroundStyle(secondaryColor)
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                Text(up.isLowPowerMode ? "Low" : up.thermalDisplayName)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.green)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.green.opacity(0.16))
                    .clipShape(RoundedRectangle(cornerRadius: 5))
            }
        case .quickControls:
            VStack(spacing: 6) {
                Rectangle()
                    .fill(isDark ? Color.white.opacity(0.11) : Color.black.opacity(0.08))
                    .frame(height: 0.75)
                HStack(spacing: 0) {
                    quickSymbol("sun.max")
                    quickSymbol(snapshot.audio.isMuted ? "speaker.slash" : "speaker.wave.2")
                    quickSymbol(snapshot.network.isConnected ? snapshot.network.interfaceKind.symbolName : "wifi.slash")
                    Image(nsImage: OrbitalSymbols.bluetoothTemplateIcon(pointSize: 15))
                        .renderingMode(.template)
                        .foregroundStyle(primaryColor.opacity(0.85))
                        .frame(maxWidth: .infinity)
                    quickSymbol("ellipsis")
                }
            }
        }
    }

    private var batteryRow: some View {
        let bat = snapshot.battery
        let pct = Double(bat.percentage ?? 100) / 100.0
        let fillColor: Color = (bat.isCharging || (bat.percentage ?? 100) >= 25) ? Color(red: 0.24, green: 0.86, blue: 0.48) : .orange
        return HStack(spacing: 10) {
            if bat.hasBattery {
                HStack(spacing: 1.5) {
                    ZStack(alignment: .leading) {
                        RoundedRectangle(cornerRadius: 3.5)
                            .stroke(primaryColor.opacity(0.85), lineWidth: 1.5)
                            .frame(width: 24, height: 13)
                        RoundedRectangle(cornerRadius: 1.8)
                            .fill(fillColor)
                            .frame(width: max(3, 19 * pct), height: 8.5)
                            .padding(.leading, 2.5)
                    }
                    RoundedRectangle(cornerRadius: 1)
                        .fill(primaryColor.opacity(0.85))
                        .frame(width: 2, height: 5.5)
                }
                .frame(width: 28)
            } else {
                Image(systemName: "powerplug.fill")
                    .font(.system(size: 17))
                    .foregroundStyle(primaryColor.opacity(0.85))
                    .frame(width: 28)
            }
            VStack(alignment: .leading, spacing: 1) {
                Text("Battery")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(primaryColor)
                Text(WidgetTelemetryFormatter.batterySubtitle(for: bat))
                    .font(.system(size: 11.5).monospacedDigit())
                    .foregroundStyle(secondaryColor)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            if bat.isCharging {
                Image(systemName: "bolt.fill")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Color(red: 0.24, green: 0.90, blue: 0.52))
            } else if bat.isLowPowerMode {
                Image(systemName: "leaf.fill")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.yellow)
            }
        }
    }

    // Same thresholds as the launcher's `WidgetUsageColor`.
    private func cpuUsageColor(_ fraction: Double) -> Color {
        fraction >= 0.88 ? .red : (fraction >= 0.72 ? .orange : accent)
    }

    private func capacityUsageColor(_ fraction: Double) -> Color {
        fraction >= 0.90 ? .red : (fraction >= 0.80 ? .orange : accent)
    }

    private func metricHeader(symbol: String, title: String, subtitle: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 18))
                .foregroundStyle(primaryColor.opacity(0.86))
                .frame(width: 28)
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(primaryColor)
                Text(subtitle)
                    .font(.system(size: 11.5).monospacedDigit())
                    .foregroundStyle(secondaryColor)
                    .lineLimit(1)
            }
        }
    }

    /// Short stacked usage bars at the trailing edge, in the subtitle's order (e.g. CPU above RAM).
    private func metricWithUsageBars(symbol: String, title: String, subtitle: String, bars: [(fraction: Double, color: Color)]) -> some View {
        HStack(spacing: 10) {
            metricHeader(symbol: symbol, title: title, subtitle: subtitle)
            Spacer(minLength: 4)
            VStack(spacing: 5) {
                ForEach(bars.indices, id: \.self) { idx in
                    let clamped = min(1.0, max(0.0, bars[idx].fraction))
                    let barHeight: CGFloat = bars.count > 1 ? 5 : 6
                    ZStack(alignment: .leading) {
                        Capsule().fill(trackColor)
                        Capsule()
                            .fill(LinearGradient(colors: [bars[idx].color.opacity(0.75), bars[idx].color], startPoint: .leading, endPoint: .trailing))
                            .frame(width: clamped <= 0.005 ? 0 : max(barHeight, 32 * CGFloat(clamped)))
                    }
                    .frame(width: 32, height: barHeight)
                }
            }
        }
    }

    /// Download and upload arrows that brighten with traffic (idle arrows stay faint).
    private func metricWithTrafficArrows(symbol: String, title: String, subtitle: String, downActivity: Double, upActivity: Double) -> some View {
        func arrow(_ name: String, _ activity: Double) -> some View {
            Image(systemName: name)
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(activity > 0 ? accent.opacity(0.5 + 0.5 * activity) : (isDark ? Color.white.opacity(0.24) : Color.black.opacity(0.20)))
                .frame(width: 11)
        }
        return HStack(spacing: 10) {
            metricHeader(symbol: symbol, title: title, subtitle: subtitle)
            Spacer(minLength: 4)
            HStack(spacing: 2) {
                arrow("arrow.down", downActivity)
                arrow("arrow.up", upActivity)
            }
        }
    }

    private func metricWithBar(symbol: String, title: String, subtitle: String, fraction: Double, barTint: Color? = nil) -> some View {
        let clamped = min(1.0, max(0.0, fraction))
        let color = barTint ?? (clamped >= 0.90 ? .red : (clamped >= 0.80 ? .orange : accent))
        return HStack(alignment: .top, spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 18))
                .foregroundStyle(primaryColor.opacity(0.86))
                .frame(width: 28)
                .padding(.top, 5)
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(primaryColor)
                Text(subtitle)
                    .font(.system(size: 11.5).monospacedDigit())
                    .foregroundStyle(secondaryColor)
                    .lineLimit(1)
                GeometryReader { g in
                    ZStack(alignment: .leading) {
                        Capsule()
                            .fill(trackColor)
                        Capsule()
                            .fill(LinearGradient(colors: [color.opacity(0.75), color], startPoint: .leading, endPoint: .trailing))
                            .frame(width: clamped <= 0.005 ? 0 : max(7, g.size.width * CGFloat(clamped)))
                    }
                }
                .frame(height: 7)
                .padding(.top, 3)
            }
        }
    }

    private func quickSymbol(_ name: String) -> some View {
        Image(systemName: name)
            .font(.system(size: 14.5))
            .foregroundStyle(primaryColor.opacity(0.85))
            .frame(maxWidth: .infinity)
    }
}

private struct WingPathShape: Shape {
    enum Kind: Sendable {
        case donut(holeRadius: CGFloat)
        case outer(inset: CGFloat)
    }

    let wing: WidgetWingLayout
    let kind: Kind

    func path(in rect: CGRect) -> Path {
        switch kind {
        case .donut(let holeRadius):
            return Path(wing.donutSilhouettePath(holeRadius: holeRadius))
        case .outer(let inset):
            return Path(wing.outerSilhouettePath(inset: inset))
        }
    }
}

private struct DonutRingShape: Shape {
    let holeRadius: CGFloat

    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.addEllipse(in: rect)
        let d = min(rect.width - 4, max(0, holeRadius * 2))
        if d > 2 {
            let holeRect = CGRect(
                x: rect.midX - d * 0.5,
                y: rect.midY - d * 0.5,
                width: d,
                height: d
            )
            path.addEllipse(in: holeRect)
        }
        return path
    }
}
