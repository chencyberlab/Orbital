import AppKit
import SwiftUI

@MainActor
private final class RingLivePreviewState: ObservableObject {
    @Published var hoveredItemID: UUID?
    @Published var previewNotice: String?
}

/// Live animated radial preview backed directly by `RingLayoutEngine`.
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
        let displayBounds = NSScreen.main?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        let layout = model.layoutEngine.layout(
            page: page,
            appearance: model.configuration.appearance,
            availableBounds: displayBounds
        )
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
                let availSide = max(100, min(geo.size.width, geo.size.height) - 24)
                let fitScale = min(1.0, availSide / max(1, layout.panelSize.width))
                let scaledSide = layout.panelSize.width * fitScale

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

                    ZStack {
                        // Donut ring surface with transparent center hole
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

                        // Concentric ring guide circles
                        if model.configuration.appearance.showRingGuides {
                            ForEach(layout.rings) { ring in
                                Circle()
                                    .stroke(discStrokeColor.opacity(0.65), lineWidth: 1)
                                    .frame(width: ring.radius * 2, height: ring.radius * 2)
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
                            .position(layout.center)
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
                                .position(itemLayout.center)
                                .onHover { inside in
                                    withAnimation(motion == .disabled ? nil : .easeOut(duration: 0.10)) {
                                        viewState.hoveredItemID = inside ? itemLayout.itemID : (viewState.hoveredItemID == itemLayout.itemID ? nil : viewState.hoveredItemID)
                                    }
                                }
                                .help(itemLayout.item.displayName)
                            }
                        }
                    }
                    .frame(width: layout.panelSize.width, height: layout.panelSize.height)
                    .scaleEffect(fitScale)
                    .frame(width: scaledSide, height: scaledSide)
                    .animation(previewAnimation, value: layout)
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
                Text("\(layout.rings.count) ring\(layout.rings.count == 1 ? "" : "s") · \(page.directItemCount) item\(page.directItemCount == 1 ? "" : "s") · \(Int(layout.panelSize.width))×\(Int(layout.panelSize.height)) pt")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
    }

    private func handlePreviewItemClick(_ item: OrbitalItem) {
        switch item.kind {
        case .folder(let folderPage):
            viewState.previewNotice = nil
            onNavigateIntoFolder(folderPage.id)
        case .application(let app):
            showTransientNotice("Preview only: “\(app.name)” is not launched from Settings.")
        }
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
