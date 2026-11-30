import CoreGraphics
import Foundation

public enum LayoutFitStatus: Equatable, Sendable {
    case fits
    case adjustedToFit(scale: CGFloat, note: String)
    case cannotFit(reason: String)

    public var isWarning: Bool {
        switch self {
        case .fits: return false
        case .adjustedToFit, .cannotFit: return true
        }
    }

    public var message: String? {
        switch self {
        case .fits: return nil
        case .adjustedToFit(_, let note): return note
        case .cannotFit(let reason): return reason
        }
    }
}

public struct ItemLayout: Identifiable, Equatable, Sendable {
    public var id: UUID { itemID }
    public let itemID: UUID
    public let item: OrbitalItem
    public let index: Int
    public let angleRadians: CGFloat
    public let center: CGPoint
    public let iconFrame: CGRect
    public let hitFrame: CGRect
    public let hoverFootprintDiameter: CGFloat
}

public struct RingLayout: Identifiable, Equatable, Sendable {
    public var id: UUID { ringID }
    public let ringID: UUID
    public let name: String
    public let ringIndex: Int
    public let radius: CGFloat
    public let innerBoundRadius: CGFloat
    public let outerBoundRadius: CGFloat
    public let effectiveIconSize: CGFloat
    public let hitDiameter: CGFloat
    public let hoverFootprintDiameter: CGFloat
    public let items: [ItemLayout]
}

public struct PageLayoutResult: Equatable, Sendable {
    public let pageID: UUID
    public let panelSize: CGSize
    public let center: CGPoint
    public let centerControlFrame: CGRect
    public let outerDiscRadius: CGFloat
    public let rings: [RingLayout]
    public let scaleFactorApplied: CGFloat
    public let fitStatus: LayoutFitStatus
    public let warnings: [String]
}

/// Minimum geometry a page should occupy: per-ring minimum radii (by ring index, inner first) and a minimum
/// disc radius. Used to open folders at the main ring's size. A floor only ever pushes rings outward, so it can
/// never cause overlap; rings beyond `ringRadii` (or a page needing more room) are laid out normally.
public struct RingSizeFloor: Equatable, Sendable {
    public let ringRadii: [CGFloat]
    public let outerDiscRadius: CGFloat

    public init(ringRadii: [CGFloat], outerDiscRadius: CGFloat) {
        self.ringRadii = ringRadii
        self.outerDiscRadius = outerDiscRadius
    }

    /// Floor matching an existing layout's ring tracks and disc size.
    public init(matching layout: PageLayoutResult) {
        self.init(ringRadii: layout.rings.map(\.radius), outerDiscRadius: layout.outerDiscRadius)
    }
}

public struct RingLayoutEngine: Sendable {
    public static let defaultCenterControlDiameter: CGFloat = 52
    public static let minimumCenterControlDiameter: CGFloat = 40
    public static let minimumUsableIconSize: CGFloat = 28
    public static let minimumUsableItemSpacing: CGFloat = 6
    public static let minimumUsableRingSpacing: CGFloat = 8
    public static let defaultOuterPadding: CGFloat = 22
    public static let screenEdgeMargin: CGFloat = 16

    public init() {}

    /// Computes pure radial geometry in top-left-origin panel coordinates (shared by flipped AppKit and SwiftUI).
    /// Default starting angle 0° places item 0 at the top (12 o'clock) and advances clockwise.
    public func layout(
        page: OrbitalPage,
        appearance: AppearanceConfiguration,
        availableBounds: CGRect,
        centerControlDiameter: CGFloat = RingLayoutEngine.defaultCenterControlDiameter,
        outerPadding: CGFloat = RingLayoutEngine.defaultOuterPadding,
        sizeFloor: RingSizeFloor? = nil
    ) -> PageLayoutResult {
        let maxUsableDiameter = max(
            120,
            min(availableBounds.width, availableBounds.height) - Self.screenEdgeMargin * 2
        )

        // 0. Honour a size floor (e.g. "folders match the main ring") whenever the result still fits on screen.
        //    Otherwise fall through to normal sizing, so a floor can never make a page fit worse.
        if let sizeFloor {
            let floored = computeCandidate(
                page: page,
                appearance: appearance,
                scale: 1.0,
                honorManualRadius: true,
                baseCenterDiameter: centerControlDiameter,
                outerPadding: outerPadding,
                sizeFloor: sizeFloor
            )
            if floored.outerDiscRadius * 2 <= maxUsableDiameter {
                return makeResult(pageID: page.id, candidate: floored, scale: 1.0, fitStatus: .fits)
            }
        }

        // 1. Try full-scale layout honoring manual radius overrides.
        let natural = computeCandidate(
            page: page,
            appearance: appearance,
            scale: 1.0,
            honorManualRadius: true,
            baseCenterDiameter: centerControlDiameter,
            outerPadding: outerPadding
        )
        if natural.outerDiscRadius * 2 <= maxUsableDiameter {
            return makeResult(pageID: page.id, candidate: natural, scale: 1.0, fitStatus: .fits)
        }

        // 2. If manual radius overrides caused overflow, try automatic compact radii at full scale.
        let hasManualRadius = page.rings.contains { $0.radiusOverride != nil }
        if hasManualRadius {
            let autoFull = computeCandidate(
                page: page,
                appearance: appearance,
                scale: 1.0,
                honorManualRadius: false,
                baseCenterDiameter: centerControlDiameter,
                outerPadding: outerPadding
            )
            if autoFull.outerDiscRadius * 2 <= maxUsableDiameter {
                return makeResult(
                    pageID: page.id,
                    candidate: autoFull,
                    scale: 1.0,
                    fitStatus: .adjustedToFit(
                        scale: 1.0,
                        note: "Manual ring radii were compacted to fit the available display space."
                    )
                )
            }
        }

        // 3. Check if the minimum usable floor fits at all.
        let minCandidate = computeCandidate(
            page: page,
            appearance: appearance,
            scale: 0.0,
            honorManualRadius: false,
            baseCenterDiameter: centerControlDiameter,
            outerPadding: outerPadding,
            forceMinimumFloor: true
        )
        if minCandidate.outerDiscRadius * 2 > maxUsableDiameter {
            let reason = "This page has too many rings or items to fit on this display (\(Int(availableBounds.width))×\(Int(availableBounds.height))) without overlapping. Move items into folders or remove a ring in Settings."
            return makeResult(
                pageID: page.id,
                candidate: minCandidate,
                scale: minCandidate.effectiveScaleRatio,
                fitStatus: .cannotFit(reason: reason),
                extraWarnings: [reason]
            )
        }

        // 4. Binary search the largest scale factor in [0.0, 1.0] that fits cleanly without overlap.
        var low: CGFloat = 0.0
        var high: CGFloat = 1.0
        var best = minCandidate
        var bestScale: CGFloat = 0.0

        for _ in 0..<22 {
            let mid = (low + high) * 0.5
            let candidate = computeCandidate(
                page: page,
                appearance: appearance,
                scale: mid,
                honorManualRadius: false,
                baseCenterDiameter: centerControlDiameter,
                outerPadding: outerPadding
            )
            if candidate.outerDiscRadius * 2 <= maxUsableDiameter {
                best = candidate
                bestScale = mid
                low = mid
            } else {
                high = mid
            }
        }

        let percent = Int((best.effectiveScaleRatio * 100).rounded())
        let note = "Layout was automatically scaled to \(percent)% to fit within display bounds without overlap."
        return makeResult(
            pageID: page.id,
            candidate: best,
            scale: best.effectiveScaleRatio,
            fitStatus: .adjustedToFit(scale: best.effectiveScaleRatio, note: note),
            extraWarnings: bestScale < 0.99 ? [note] : []
        )
    }

    /// Lays out any page in `root`'s tree, applying `appearance.folderSizing`: with `.matchMainRing`, folder pages
    /// are never smaller than the main ring and put their rings on its tracks. The launcher and the Settings preview
    /// both use this so they always agree. Pass `rootLayout` when the root's layout for the same bounds is cached.
    public func layout(
        page: OrbitalPage,
        inRoot root: OrbitalPage,
        appearance: AppearanceConfiguration,
        availableBounds: CGRect,
        rootLayout: PageLayoutResult? = nil
    ) -> PageLayoutResult {
        guard page.id != root.id, appearance.folderSizing == .matchMainRing else {
            return layout(page: page, appearance: appearance, availableBounds: availableBounds)
        }
        let main = rootLayout ?? layout(page: root, appearance: appearance, availableBounds: availableBounds)
        return layout(
            page: page,
            appearance: appearance,
            availableBounds: availableBounds,
            sizeFloor: RingSizeFloor(matching: main)
        )
    }

    /// Converts a top-left-origin layout point to standard unflipped AppKit bottom-left coordinates.
    public static func unflippedAppKitPoint(_ point: CGPoint, panelHeight: CGFloat) -> CGPoint {
        CGPoint(x: point.x, y: panelHeight - point.y)
    }

    /// Computes panel origin in global AppKit screen coordinates (bottom-left origin),
    /// clamping safely inside usableScreenFrame (including displays with negative origins).
    public static func clampedPanelOrigin(
        panelSize: CGSize,
        anchorPoint: CGPoint,
        usableScreenFrame: CGRect,
        positionMode: OpeningPosition
    ) -> CGPoint {
        let desiredCenter: CGPoint
        switch positionMode {
        case .cursor:
            desiredCenter = anchorPoint
        case .displayCenter:
            desiredCenter = CGPoint(x: usableScreenFrame.midX, y: usableScreenFrame.midY)
        }

        var originX = desiredCenter.x - panelSize.width * 0.5
        var originY = desiredCenter.y - panelSize.height * 0.5

        if panelSize.width >= usableScreenFrame.width {
            originX = usableScreenFrame.midX - panelSize.width * 0.5
        } else {
            let minX = usableScreenFrame.minX
            let maxX = usableScreenFrame.maxX - panelSize.width
            originX = min(max(originX, minX), maxX)
        }

        if panelSize.height >= usableScreenFrame.height {
            originY = usableScreenFrame.midY - panelSize.height * 0.5
        } else {
            let minY = usableScreenFrame.minY
            let maxY = usableScreenFrame.maxY - panelSize.height
            originY = min(max(originY, minY), maxY)
        }

        return CGPoint(x: originX.rounded(), y: originY.rounded())
    }

    /// Mathematical invariant checker verifying zero overlaps between items, rings, and center control.
    public static func verifyNoOverlaps(_ layout: PageLayoutResult, tolerance: CGFloat = 0.5) -> [String] {
        var violations: [String] = []
        let centerRadius = layout.centerControlFrame.width * 0.5

        for ring in layout.rings {
            if ring.innerBoundRadius + tolerance < centerRadius {
                violations.append("Ring '\(ring.name)' inner bound (\(ring.innerBoundRadius)) overlaps center control (\(centerRadius)).")
            }

            let count = ring.items.count
            if count >= 2 {
                for i in 0..<count {
                    for j in (i + 1)..<count {
                        let a = ring.items[i]
                        let b = ring.items[j]
                        let dist = hypot(a.center.x - b.center.x, a.center.y - b.center.y)
                        let minRequired = (a.hoverFootprintDiameter + b.hoverFootprintDiameter) * 0.5
                        if dist + tolerance < minRequired {
                            violations.append("Items \(i) and \(j) in ring '\(ring.name)' overlap: dist=\(dist) < required=\(minRequired).")
                        }
                    }
                }
            }
        }

        if layout.rings.count >= 2 {
            for idx in 0..<(layout.rings.count - 1) {
                let inner = layout.rings[idx]
                let outer = layout.rings[idx + 1]
                if outer.innerBoundRadius + tolerance < inner.outerBoundRadius {
                    violations.append("Ring '\(outer.name)' inner bound (\(outer.innerBoundRadius)) overlaps ring '\(inner.name)' outer bound (\(inner.outerBoundRadius)).")
                }
            }
        }

        return violations
    }

    // MARK: - Internal Geometry Calculation

    private struct CandidateRing {
        let ring: OrbitalRing
        let ringIndex: Int
        let radius: CGFloat
        let innerBoundRadius: CGFloat
        let outerBoundRadius: CGFloat
        let effectiveIconSize: CGFloat
        let hitDiameter: CGFloat
        let hoverFootprintDiameter: CGFloat
        let startAngleRadians: CGFloat
    }

    private struct CandidateLayout {
        let centerControlDiameter: CGFloat
        let outerDiscRadius: CGFloat
        let rings: [CandidateRing]
        let warnings: [String]
        let effectiveScaleRatio: CGFloat
    }

    private func computeCandidate(
        page: OrbitalPage,
        appearance: AppearanceConfiguration,
        scale: CGFloat,
        honorManualRadius: Bool,
        baseCenterDiameter: CGFloat,
        outerPadding: CGFloat,
        forceMinimumFloor: Bool = false,
        sizeFloor: RingSizeFloor? = nil
    ) -> CandidateLayout {
        let hoverScale = CGFloat(max(1.0, appearance.hoverScale))
        let globalBaseIcon = CGFloat(appearance.iconSize)
        let globalBaseRingSpacing = CGFloat(appearance.ringSpacing)

        let interpolatedRingSpacing: CGFloat
        let interpolatedCenterDiameter: CGFloat
        let effectivePadding: CGFloat
        if forceMinimumFloor {
            interpolatedRingSpacing = Self.minimumUsableRingSpacing
            interpolatedCenterDiameter = Self.minimumCenterControlDiameter
            effectivePadding = max(12, outerPadding * 0.65)
        } else {
            interpolatedRingSpacing = lerp(Self.minimumUsableRingSpacing, max(Self.minimumUsableRingSpacing, globalBaseRingSpacing), t: scale)
            interpolatedCenterDiameter = lerp(Self.minimumCenterControlDiameter, max(Self.minimumCenterControlDiameter, baseCenterDiameter), t: scale)
            effectivePadding = lerp(max(12, outerPadding * 0.65), outerPadding, t: scale)
        }

        var previousOuterRadius = interpolatedCenterDiameter * 0.5
        var candidateRings: [CandidateRing] = []
        var warnings: [String] = []
        var referenceIconRatio: CGFloat = 1.0

        for (ringIndex, ring) in page.rings.enumerated() {
            let rawIcon = CGFloat(ring.iconSizeOverride ?? appearance.iconSize)
            let rawItemSpacing = CGFloat(ring.minimumItemSpacingOverride ?? appearance.minimumItemSpacing)

            let iconSize: CGFloat
            let itemSpacing: CGFloat
            if forceMinimumFloor {
                iconSize = Self.minimumUsableIconSize
                itemSpacing = Self.minimumUsableItemSpacing
            } else {
                iconSize = lerp(Self.minimumUsableIconSize, max(Self.minimumUsableIconSize, rawIcon), t: scale)
                itemSpacing = lerp(Self.minimumUsableItemSpacing, max(Self.minimumUsableItemSpacing, rawItemSpacing), t: scale)
            }

            if ringIndex == 0 && globalBaseIcon > 0 {
                referenceIconRatio = min(1.0, iconSize / globalBaseIcon)
            }

            let hitDiameter = max(iconSize + 10, iconSize * hoverScale)
            let hoverFootprint = max(hitDiameter, iconSize * hoverScale + 4)

            // Minimum radius required to clear the center control or the previous ring.
            let minRadiusFromInner = previousOuterRadius + interpolatedRingSpacing + hoverFootprint * 0.5

            // Minimum radius required so adjacent items on this ring never overlap (even when hovered).
            let itemCount = ring.items.count
            let minRadiusFromItems: CGFloat
            if itemCount >= 2 {
                let sinHalfAngle = sin(CGFloat.pi / CGFloat(itemCount))
                minRadiusFromItems = (hoverFootprint + itemSpacing) / (2.0 * sinHalfAngle)
            } else {
                minRadiusFromItems = 0
            }

            var radius = max(minRadiusFromInner, minRadiusFromItems)

            if honorManualRadius, let manual = ring.radiusOverride {
                let requested = CGFloat(manual)
                if requested < radius {
                    warnings.append("Ring '\(ring.name)' manual radius (\(Int(requested)) pt) was raised to \(Int(ceil(radius))) pt to prevent overlap.")
                } else {
                    radius = requested
                }
            }

            // Optional floor: sit on (or outside) the matching ring track of the reference page.
            if let sizeFloor, ringIndex < sizeFloor.ringRadii.count {
                radius = max(radius, sizeFloor.ringRadii[ringIndex])
            }

            let innerBound = radius - hoverFootprint * 0.5
            let outerBound = radius + hoverFootprint * 0.5

            // 0° means 12 o'clock (top) in flipped coordinates (-pi/2 in standard cos/sin polar math).
            let startDeg = CGFloat(ring.startingAngleDegreesOverride ?? appearance.startingAngleDegrees)
            let startRad = (-CGFloat.pi * 0.5) + (startDeg * CGFloat.pi / 180.0)

            candidateRings.append(
                CandidateRing(
                    ring: ring,
                    ringIndex: ringIndex,
                    radius: radius,
                    innerBoundRadius: innerBound,
                    outerBoundRadius: outerBound,
                    effectiveIconSize: iconSize,
                    hitDiameter: hitDiameter,
                    hoverFootprintDiameter: hoverFootprint,
                    startAngleRadians: startRad
                )
            )
            previousOuterRadius = outerBound
        }

        var outerDiscRadius: CGFloat
        if let last = candidateRings.last {
            outerDiscRadius = last.outerBoundRadius + effectivePadding
        } else {
            outerDiscRadius = interpolatedCenterDiameter * 0.5 + 44 + effectivePadding
        }
        if let sizeFloor {
            outerDiscRadius = max(outerDiscRadius, sizeFloor.outerDiscRadius)
        }

        if page.rings.isEmpty {
            referenceIconRatio = forceMinimumFloor ? (Self.minimumUsableIconSize / max(1, globalBaseIcon)) : max(0.5, scale)
        }

        return CandidateLayout(
            centerControlDiameter: interpolatedCenterDiameter,
            outerDiscRadius: ceil(outerDiscRadius),
            rings: candidateRings,
            warnings: warnings,
            effectiveScaleRatio: referenceIconRatio
        )
    }

    private func makeResult(
        pageID: UUID,
        candidate: CandidateLayout,
        scale: CGFloat,
        fitStatus: LayoutFitStatus,
        extraWarnings: [String] = []
    ) -> PageLayoutResult {
        let diameter = candidate.outerDiscRadius * 2.0
        let panelSize = CGSize(width: diameter, height: diameter)
        let center = CGPoint(x: candidate.outerDiscRadius, y: candidate.outerDiscRadius)
        let centerControlFrame = CGRect(
            x: center.x - candidate.centerControlDiameter * 0.5,
            y: center.y - candidate.centerControlDiameter * 0.5,
            width: candidate.centerControlDiameter,
            height: candidate.centerControlDiameter
        )

        let ringLayouts: [RingLayout] = candidate.rings.map { cr in
            let count = cr.ring.items.count
            let items: [ItemLayout] = cr.ring.items.enumerated().map { idx, item in
                let angle: CGFloat
                if count <= 1 {
                    angle = cr.startAngleRadians
                } else {
                    angle = cr.startAngleRadians + (2.0 * CGFloat.pi * CGFloat(idx) / CGFloat(count))
                }
                let itemCenter = CGPoint(
                    x: center.x + cr.radius * cos(angle),
                    y: center.y + cr.radius * sin(angle)
                )
                let iconFrame = CGRect(
                    x: itemCenter.x - cr.effectiveIconSize * 0.5,
                    y: itemCenter.y - cr.effectiveIconSize * 0.5,
                    width: cr.effectiveIconSize,
                    height: cr.effectiveIconSize
                )
                let hitFrame = CGRect(
                    x: itemCenter.x - cr.hitDiameter * 0.5,
                    y: itemCenter.y - cr.hitDiameter * 0.5,
                    width: cr.hitDiameter,
                    height: cr.hitDiameter
                )
                return ItemLayout(
                    itemID: item.id,
                    item: item,
                    index: idx,
                    angleRadians: angle,
                    center: itemCenter,
                    iconFrame: iconFrame,
                    hitFrame: hitFrame,
                    hoverFootprintDiameter: cr.hoverFootprintDiameter
                )
            }

            return RingLayout(
                ringID: cr.ring.id,
                name: cr.ring.name,
                ringIndex: cr.ringIndex,
                radius: cr.radius,
                innerBoundRadius: cr.innerBoundRadius,
                outerBoundRadius: cr.outerBoundRadius,
                effectiveIconSize: cr.effectiveIconSize,
                hitDiameter: cr.hitDiameter,
                hoverFootprintDiameter: cr.hoverFootprintDiameter,
                items: items
            )
        }

        return PageLayoutResult(
            pageID: pageID,
            panelSize: panelSize,
            center: center,
            centerControlFrame: centerControlFrame,
            outerDiscRadius: candidate.outerDiscRadius,
            rings: ringLayouts,
            scaleFactorApplied: scale,
            fitStatus: fitStatus,
            warnings: candidate.warnings + extraWarnings
        )
    }

    private func lerp(_ a: CGFloat, _ b: CGFloat, t: CGFloat) -> CGFloat {
        let clamped = min(max(t, 0.0), 1.0)
        return a + (b - a) * clamped
    }
}
