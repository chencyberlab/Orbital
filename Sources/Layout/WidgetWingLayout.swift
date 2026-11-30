import CoreGraphics
import Foundation

/// Resolved side where the widget wing is positioned relative to the radial ring.
public enum WidgetHorizontalSide: String, Equatable, Hashable, Sendable {
    case right
    case left
}

/// Positioned widget row inside the composed launcher coordinates (flipped, top-left origin).
public struct WidgetRowLayout: Identifiable, Equatable, Sendable {
    public var id: UUID { item.id }
    public let item: WidgetItem
    public let frame: CGRect
}

/// Pure, deterministic geometry composing a `PageLayoutResult` (the circular ring)
/// with an optional side widget panel (either organically fused or floating beside the ring).
/// All coordinates live in flipped (top-left origin) space matching `RingLayoutEngine`.
public struct WidgetWingLayout: Equatable, Sendable {
    public let side: WidgetHorizontalSide
    public let style: WidgetPanelStyle
    public let composedSize: CGSize
    public let discOrigin: CGPoint
    public let discCenter: CGPoint
    public let outerDiscRadius: CGFloat
    public let wingFrame: CGRect
    public let wingCornerRadius: CGFloat
    public let neckGap: CGFloat
    public let rows: [WidgetRowLayout]

    public static let connectedNeckGap: CGFloat = 6
    public static let floatingGap: CGFloat = 14

    /// Picks `.right` or `.left` based on the user's placement preference and available screen room around the cursor.
    public static func resolveSide(
        placement: WidgetPlacement,
        anchorPoint: CGPoint,
        ringLayout: PageLayoutResult,
        widgets: WidgetConfiguration,
        usableScreenFrame: CGRect
    ) -> WidgetHorizontalSide {
        switch placement {
        case .right:
            return .right
        case .left:
            return .left
        case .auto:
            let gap = widgets.style == .connected ? connectedNeckGap : floatingGap
            let neededRight = ringLayout.outerDiscRadius + gap + widgets.panelWidth.pointWidth + RingLayoutEngine.screenEdgeMargin
            let roomRight = usableScreenFrame.maxX - anchorPoint.x
            let roomLeft = anchorPoint.x - usableScreenFrame.minX
            if roomRight >= neededRight || roomRight >= roomLeft {
                return .right
            }
            return .left
        }
    }

    /// Screen area the ring layout may use once room for the side panel is reserved, so the ring auto-fits
    /// beside the panel instead of being clamped off-screen. Returns `screenVisibleFrame` when widgets are off.
    public static func ringBounds(forScreenVisibleFrame screenVisibleFrame: CGRect, widgets: WidgetConfiguration) -> CGRect {
        guard widgets.isEffectivelyVisible else { return screenVisibleFrame }
        let gap = widgets.style == .connected ? connectedNeckGap : floatingGap
        let reservedWidth = gap + widgets.panelWidth.pointWidth
        return CGRect(
            x: screenVisibleFrame.minX,
            y: screenVisibleFrame.minY,
            width: max(240, screenVisibleFrame.width - reservedWidth),
            height: screenVisibleFrame.height
        )
    }

    /// Computes unified geometry for the ring + side widget panel, or returns `nil` when widgets are disabled/empty.
    public static func compute(
        ringLayout: PageLayoutResult,
        widgets: WidgetConfiguration,
        side: WidgetHorizontalSide
    ) -> WidgetWingLayout? {
        guard widgets.isEffectivelyVisible else { return nil }

        let items = Array(widgets.items.prefix(WidgetConfiguration.maxWidgetCount))
        let topPadding: CGFloat = 14
        let bottomPadding: CGFloat = 14
        let innerPadding: CGFloat = widgets.style == .connected ? 16 : 15
        let outerPadding: CGFloat = 15
        let rowSpacing: CGFloat = items.count >= 5 ? 6 : 7

        let contentHeight = items.reduce(CGFloat(0)) { $0 + $1.kind.rowHeight }
            + rowSpacing * CGFloat(max(0, items.count - 1))
        let wingHeight = ceil(max(92, contentHeight + topPadding + bottomPadding))
        let wingWidth = widgets.panelWidth.pointWidth
        let neckGap: CGFloat = widgets.style == .connected ? connectedNeckGap : floatingGap

        let discDiameter = ringLayout.outerDiscRadius * 2.0
        let composedWidth = ceil(discDiameter + neckGap + wingWidth)
        let composedHeight = ceil(max(discDiameter, wingHeight))
        let composedSize = CGSize(width: composedWidth, height: composedHeight)

        let discOriginX: CGFloat = (side == .right) ? 0 : (neckGap + wingWidth)
        let discOriginY: CGFloat = ((composedHeight - discDiameter) * 0.5).rounded()
        let discOrigin = CGPoint(x: discOriginX, y: discOriginY)
        let discCenter = CGPoint(
            x: discOrigin.x + ringLayout.center.x,
            y: discOrigin.y + ringLayout.center.y
        )

        let wingX: CGFloat = (side == .right)
            ? (discCenter.x + ringLayout.outerDiscRadius + neckGap)
            : 0
        let wingY: CGFloat = ((composedHeight - wingHeight) * 0.5).rounded()
        let wingFrame = CGRect(x: wingX, y: wingY, width: wingWidth, height: wingHeight)
        let cornerRadius = max(16, min(24, min(wingHeight * 0.24, wingWidth * 0.22)))

        let rowX = (side == .right)
            ? (wingFrame.minX + innerPadding)
            : (wingFrame.minX + outerPadding)
        let rowWidth = max(60, wingFrame.width - innerPadding - outerPadding)
        var cursorY = wingFrame.minY + ((wingFrame.height - contentHeight) * 0.5).rounded()

        var rowLayouts: [WidgetRowLayout] = []
        rowLayouts.reserveCapacity(items.count)
        for item in items {
            let h = item.kind.rowHeight
            let frame = CGRect(x: rowX, y: cursorY, width: rowWidth, height: h)
            rowLayouts.append(WidgetRowLayout(item: item, frame: frame))
            cursorY += h + rowSpacing
        }

        return WidgetWingLayout(
            side: side,
            style: widgets.style,
            composedSize: composedSize,
            discOrigin: discOrigin,
            discCenter: discCenter,
            outerDiscRadius: ringLayout.outerDiscRadius,
            wingFrame: wingFrame,
            wingCornerRadius: cornerRadius,
            neckGap: neckGap,
            rows: rowLayouts
        )
    }

    /// Computes the panel's global bottom-left origin in AppKit screen coordinates.
    /// In `.cursor` mode, keeps the main ring's centre anchored directly on the cursor (preserving muscle memory)
    /// while clamping the entire composed ring + wing rect safely inside `usableScreenFrame`.
    public static func clampedComposedPanelOrigin(
        wingLayout: WidgetWingLayout,
        anchorPoint: CGPoint,
        usableScreenFrame: CGRect,
        positionMode: OpeningPosition
    ) -> CGPoint {
        let size = wingLayout.composedSize
        var originX: CGFloat
        var originY: CGFloat

        switch positionMode {
        case .cursor:
            // `discCenter` is in flipped coordinates; convert its y offset to unflipped AppKit offset from bottom.
            let unflippedDiscCenterY = size.height - wingLayout.discCenter.y
            originX = anchorPoint.x - wingLayout.discCenter.x
            originY = anchorPoint.y - unflippedDiscCenterY
        case .displayCenter:
            originX = usableScreenFrame.midX - size.width * 0.5
            originY = usableScreenFrame.midY - size.height * 0.5
        }

        if size.width >= usableScreenFrame.width {
            originX = usableScreenFrame.midX - size.width * 0.5
        } else {
            originX = min(max(originX, usableScreenFrame.minX), usableScreenFrame.maxX - size.width)
        }

        if size.height >= usableScreenFrame.height {
            originY = usableScreenFrame.midY - size.height * 0.5
        } else {
            originY = min(max(originY, usableScreenFrame.minY), usableScreenFrame.maxY - size.height)
        }

        return CGPoint(x: originX.rounded(), y: originY.rounded())
    }

    // MARK: - Unified Silhouette & Border Paths (Flipped Coordinates)

    /// Outer boundary path covering both the circular ring and the widget panel (inset optionally for crisp 1pt borders).
    ///
    /// `.connected` is the plain union of the disc and a rounded panel whose inner end tucks under the ring,
    /// so the panel's top and bottom edges run straight into the circle (no curved neck).
    /// `.floating` keeps the disc and a separate rounded card side by side.
    public func outerSilhouettePath(inset: CGFloat = 0) -> CGPath {
        let disc = discPath(inset: inset)
        let panel = panelPath(inset: inset)
        switch style {
        case .connected:
            return disc.union(panel)
        case .floating:
            let path = CGMutablePath()
            path.addPath(disc)
            path.addPath(panel)
            return path
        }
    }

    /// Unified donut + widget silhouette path with the open center hole cut out.
    /// Built with a boolean subtraction so BOTH nonzero winding (`CALayer.shadowPath`) and even-odd fill
    /// (`CAShapeLayer` masks & `NSVisualEffectView.maskImage`) leave the hole transparent.
    public func donutSilhouettePath(holeRadius: CGFloat) -> CGPath {
        let outer = outerSilhouettePath(inset: 0)
        let clampedHole = min(outerDiscRadius - 4, max(0, holeRadius))
        guard clampedHole > 1 else { return outer }
        let hole = CGPath(
            ellipseIn: CGRect(
                x: discCenter.x - clampedHole,
                y: discCenter.y - clampedHole,
                width: clampedHole * 2,
                height: clampedHole * 2
            ),
            transform: nil
        )
        return outer.subtracting(hole)
    }

    /// Returns true if `point` (in composed flipped coordinates) lies inside the visible ring or widget surface
    /// (excluding the open center hole when at Root).
    public func contains(point: CGPoint, holeRadius: CGFloat, isAtRoot: Bool) -> Bool {
        let dist = hypot(point.x - discCenter.x, point.y - discCenter.y)
        if isAtRoot && dist < holeRadius {
            return false
        }
        if dist <= outerDiscRadius {
            return true
        }
        return panelContains(point)
    }

    /// True if `point` falls inside the widget panel area (outside the circular disc),
    /// used to suppress magnetic ring targeting while interacting with widgets.
    public func isPointInWidgetArea(_ point: CGPoint) -> Bool {
        let dist = hypot(point.x - discCenter.x, point.y - discCenter.y)
        if dist <= outerDiscRadius {
            return false
        }
        return panelContains(point)
    }

    // MARK: - Panel Geometry

    /// The rounded panel behind the widget rows. For `.connected` it extends under the ring to the disc centre
    /// (hidden by the disc wherever the panel is shorter than the ring), giving straight joins into the circle.
    func panelRect(inset: CGFloat = 0) -> CGRect {
        switch style {
        case .floating:
            return wingFrame.insetBy(dx: inset, dy: inset)
        case .connected:
            let minX: CGFloat
            let maxX: CGFloat
            switch side {
            case .right:
                minX = discCenter.x
                maxX = wingFrame.maxX - inset
            case .left:
                minX = wingFrame.minX + inset
                maxX = discCenter.x
            }
            return CGRect(
                x: minX,
                y: wingFrame.minY + inset,
                width: max(8, maxX - minX),
                height: max(8, wingFrame.height - inset * 2)
            )
        }
    }

    private func panelPath(inset: CGFloat) -> CGPath {
        let rect = panelRect(inset: inset)
        // CGPath(roundedRect:) requires each corner radius to fit within half the rect.
        let radius = max(0, min(wingCornerRadius - inset, rect.width * 0.5, rect.height * 0.5))
        return CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
    }

    private func discPath(inset: CGFloat) -> CGPath {
        let r = max(4, outerDiscRadius - inset)
        return CGPath(
            ellipseIn: CGRect(x: discCenter.x - r, y: discCenter.y - r, width: r * 2, height: r * 2),
            transform: nil
        )
    }

    private func panelContains(_ point: CGPoint) -> Bool {
        let rect = panelRect()
        guard rect.contains(point) else { return false }
        return panelPath(inset: 0).contains(point)
    }
}
