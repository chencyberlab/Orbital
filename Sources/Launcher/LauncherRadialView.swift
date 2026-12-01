import AppKit
import QuartzCore

/// Pure AppKit + Core Animation radial launcher view in flipped (top-left origin) coordinates
/// matching `RingLayoutEngine` 1:1 with GPU-composited entrance, exit, hover, press, and folder animations.
@MainActor
public final class LauncherRadialView: NSView {
    public var onItemActivated: ((OrbitalItem) -> Void)?
    public var onCenterControlActivated: (() -> Void)?
    public var onClickOutsideDisc: (() -> Void)?
    public var onRequestEditSettings: (() -> Void)?
    public var onWidgetAction: ((WidgetAction) -> Void)?
    /// Supplies the right-click menu for an item (nil = no menu).
    public var contextMenuProvider: ((OrbitalItem) -> NSMenu?)?

    private var currentLayout: PageLayoutResult?
    private var currentWingLayout: WidgetWingLayout?
    /// Cache key + image for the unified ring/wing vibrancy mask, so re-opening with unchanged geometry
    /// reuses the rendered mask instead of rasterising a new full-size bitmap every time.
    private var unifiedMaskCache: (key: UnifiedMaskKey, image: NSImage)?
    /// Same for the plain donut mask used on folder pages (and the root page without widgets).
    private var donutMaskCache: (key: DonutMaskKey, image: NSImage)?
    private var currentAppearance: AppearanceConfiguration = .default
    private var showTooltips: Bool = true
    private var showShortcutDestinationsInTooltips: Bool = true
    private var isAtRoot: Bool = true
    private var currentFolderTitle: String?
    /// "Root › Folder › Subfolder" style path shown in the title pill inside folders.
    private var breadcrumbTitle: String?
    /// When on, any point on the disc annulus targets the nearest item (no dead zones between icons).
    private var magneticSelection = true

    /// How the current target was chosen; keyboard targets get a visible focus ring.
    private enum TargetSource {
        case pointer
        case keyboard
    }

    /// The single item that Return / click-on-background would activate (hovered or keyboard-focused).
    private weak var targetItemView: LauncherItemView?
    private var targetSource: TargetSource = .pointer
    /// Type-to-search query for the current page.
    private(set) var searchQuery = ""
    /// Item pressed via a click on the disc background (magnetic selection), activated on mouse-up.
    private weak var backgroundPressTarget: LauncherItemView?

    // Stable layered hierarchy inside the panel
    private let rootContainer = FlippedView()
    private let shadowLayer = CALayer()
    private let backdropView = NSVisualEffectView()
    private let solidBackdropView = FlippedView()
    private let chromeOverlayView = FlippedView()
    private let ringGuidesLayer = CAShapeLayer()
    private let outerBorderLayer = CAShapeLayer()
    private let innerBorderLayer = CAShapeLayer()
    private let solidBackdropMaskLayer = CAShapeLayer()
    private var activePageContainer = FlippedView()
    private var outgoingPageContainers: [NSView] = []
    private let widgetWingView = LauncherWidgetWingView()
    private let centerButton = LauncherCenterButton()
    private let tooltipView = PillLabelView()
    private let emptyStateStack = FlippedView()
    private let warningBanner = WarningPillView()
    /// Folder path / search query pill straddling the top edge of the disc.
    private let titlePill = PillLabelView()
    private var hoverTrackingArea: NSTrackingArea?

    public override var isFlipped: Bool { true }
    /// The launcher can stay on screen without being the focused window (after opening an item with "Keep Orbital
    /// open"), so the first click must act rather than only focusing the panel.
    public override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setupViewHierarchy()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func setupViewHierarchy() {
        wantsLayer = true
        layer?.masksToBounds = false

        rootContainer.wantsLayer = true
        rootContainer.layer?.masksToBounds = false
        addSubview(rootContainer)

        // Shadow layer behind circular backdrop
        shadowLayer.shadowColor = NSColor.black.cgColor
        shadowLayer.shadowOpacity = 0.28
        shadowLayer.shadowRadius = 22
        shadowLayer.shadowOffset = CGSize(width: 0, height: -4)
        shadowLayer.backgroundColor = NSColor.clear.cgColor
        rootContainer.layer?.addSublayer(shadowLayer)

        // Translucent native material backdrop (clipped to a true circle via maskImage)
        backdropView.blendingMode = .behindWindow
        backdropView.material = .hudWindow
        backdropView.state = .active
        backdropView.wantsLayer = true
        rootContainer.addSubview(backdropView)

        // Opaque fallback for Reduce Transparency accessibility mode
        solidBackdropView.wantsLayer = true
        solidBackdropView.layer?.masksToBounds = true
        solidBackdropMaskLayer.fillRule = .evenOdd
        solidBackdropView.layer?.mask = solidBackdropMaskLayer
        solidBackdropView.isHidden = true
        rootContainer.addSubview(solidBackdropView)

        // Dedicated layer-backed chrome overlay above the backdrop views so borders, separator arc,
        // and ring guides maintain deterministic z-order above `solidBackdropView` and `backdropView`.
        chromeOverlayView.wantsLayer = true
        chromeOverlayView.layer?.masksToBounds = false
        chromeOverlayView.isInteractive = false
        rootContainer.addSubview(chromeOverlayView)

        // Subtle concentric ring guide tracks and circular edge hairlines (outer + inner hole rim)
        ringGuidesLayer.fillColor = nil
        ringGuidesLayer.lineWidth = 1.0
        chromeOverlayView.layer?.addSublayer(ringGuidesLayer)

        outerBorderLayer.fillColor = nil
        outerBorderLayer.lineWidth = 1.0
        chromeOverlayView.layer?.addSublayer(outerBorderLayer)

        innerBorderLayer.fillColor = nil
        innerBorderLayer.lineWidth = 1.0
        chromeOverlayView.layer?.addSublayer(innerBorderLayer)

        activePageContainer.wantsLayer = true
        activePageContainer.layer?.masksToBounds = false
        rootContainer.addSubview(activePageContainer)

        widgetWingView.isHidden = true
        widgetWingView.onWidgetAction = { [weak self] action in
            self?.onWidgetAction?(action)
        }
        rootContainer.addSubview(widgetWingView)

        // Empty state & fit warning overlays
        emptyStateStack.wantsLayer = true
        emptyStateStack.isHidden = true
        rootContainer.addSubview(emptyStateStack)

        warningBanner.isHidden = true
        warningBanner.onEditClicked = { [weak self] in
            self?.onRequestEditSettings?()
        }
        rootContainer.addSubview(warningBanner)

        // Center back control (shown inside folders)
        centerButton.onClick = { [weak self] in
            self?.onCenterControlActivated?()
        }
        rootContainer.addSubview(centerButton)

        // Folder path / search pill (decorative; never intercepts clicks)
        titlePill.isHidden = true
        titlePill.ignoresHitTesting = true
        rootContainer.addSubview(titlePill)

        // Hover tooltip pill
        tooltipView.isHidden = true
        tooltipView.alphaValue = 0
        tooltipView.ignoresHitTesting = true
        rootContainer.addSubview(tooltipView)
    }

    // MARK: - Appearance & Rendering

    public func applyThemeAndAccessibility(appearance: AppearanceConfiguration) {
        self.currentAppearance = appearance

        switch appearance.theme {
        case .adaptive:
            self.appearance = nil
        case .light:
            self.appearance = NSAppearance(named: .aqua)
        case .dark:
            self.appearance = NSAppearance(named: .darkAqua)
        }

        let reduceTransparency = AccessibilitySupport.systemReduceTransparency
        let effectiveDark = isEffectiveDarkAppearance()
        let accent = appearance.accent.nsColor
        let isSolid = reduceTransparency || appearance.backdropStyle == .solid

        backdropView.isHidden = isSolid
        // The solid view doubles as the accent wash over the glass for the Tinted style.
        solidBackdropView.isHidden = !(isSolid || appearance.backdropStyle == .tinted)

        if isSolid {
            solidBackdropView.layer?.backgroundColor = LauncherPalette.solidSurface(isDark: effectiveDark).cgColor
            backdropView.alphaValue = 1.0
        } else {
            backdropView.material = effectiveDark ? .hudWindow : .popover
            backdropView.alphaValue = CGFloat(appearance.opacity)
            if appearance.backdropStyle == .tinted {
                solidBackdropView.layer?.backgroundColor = LauncherPalette.tintOverlay(accent: accent, isDark: effectiveDark).cgColor
            }
        }

        ringGuidesLayer.strokeColor = (effectiveDark
            ? NSColor.white.withAlphaComponent(0.10)
            : NSColor.black.withAlphaComponent(0.08)).cgColor

        // Same subtle hairline rim with or without side widgets.
        let rimStroke = (effectiveDark
            ? NSColor.white.withAlphaComponent(0.18)
            : NSColor.black.withAlphaComponent(0.12)).cgColor
        outerBorderLayer.strokeColor = rimStroke
        innerBorderLayer.strokeColor = rimStroke

        centerButton.applyStyle(
            isDark: effectiveDark,
            reduceTransparency: reduceTransparency,
            opacity: CGFloat(appearance.opacity)
        )
        tooltipView.applyStyle(isDark: effectiveDark, prominent: true)
        titlePill.applyStyle(isDark: effectiveDark, prominent: false)
    }

    public func render(
        layout: PageLayoutResult,
        page: OrbitalPage,
        appearance: AppearanceConfiguration,
        showTooltips: Bool,
        isAtRoot: Bool,
        iconCache: IconCache,
        applicationService: ApplicationService,
        shortcutService: ShortcutService = ShortcutService(),
        showShortcutDestinationsInTooltips: Bool = true,
        magneticSelection: Bool = true,
        breadcrumbTitle: String? = nil,
        widgets: WidgetConfiguration = .default,
        wingLayout: WidgetWingLayout? = nil,
        telemetry: SystemTelemetrySnapshot = .placeholder
    ) {
        self.currentLayout = layout
        self.currentWingLayout = wingLayout
        self.showTooltips = showTooltips
        self.showShortcutDestinationsInTooltips = showShortcutDestinationsInTooltips
        self.isAtRoot = isAtRoot
        self.currentFolderTitle = isAtRoot ? nil : page.name
        self.breadcrumbTitle = breadcrumbTitle
        self.magneticSelection = magneticSelection
        searchQuery = ""

        clearOutgoingContainers()
        applyThemeAndAccessibility(appearance: appearance)
        layoutBackdrop(for: layout, telemetry: telemetry)

        let newContainer = buildPageContainer(
            layout: layout,
            page: page,
            appearance: appearance,
            iconCache: iconCache,
            applicationService: applicationService,
            shortcutService: shortcutService
        )
        activePageContainer.removeFromSuperview()
        activePageContainer = newContainer
        rootContainer.addSubview(activePageContainer, positioned: .below, relativeTo: widgetWingView)
        targetItemView = nil
        backgroundPressTarget = nil

        updateOverlays(layout: layout, page: page, isAtRoot: isAtRoot)
        hideTooltip(animated: false)
        refreshHoverFromCurrentMouseLocation()
    }

    /// Updates live telemetry inside the side widget panel without touching the ring.
    public func updateWidgetTelemetry(_ snapshot: SystemTelemetrySnapshot) {
        guard currentWingLayout != nil else { return }
        widgetWingView.updateTelemetry(snapshot)
    }

    // MARK: - Animations

    /// Sets Frame-0 entrance state with implicit animations disabled BEFORE ordering the panel on screen,
    /// eliminating any 1-frame flash or position jump.
    public func prepareForEntrance(motion: MotionStyle) {
        guard let rootLayer = rootContainer.layer else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        rootLayer.removeAllAnimations()
        removeItemEntranceAnimations(in: activePageContainer)
        widgetWingView.removeEntranceAnimations()
        switch motion {
        case .disabled:
            rootLayer.opacity = 1.0
            rootLayer.transform = CATransform3DIdentity
        case .reduced:
            rootLayer.opacity = 0.0
            rootLayer.transform = CATransform3DIdentity
        case .full:
            rootLayer.opacity = 0.0
            rootLayer.transform = Self.scaleTransform(scale: entranceDiscScale, around: rootScaleAnchorPoint())
        }
        CATransaction.commit()
    }

    /// With Bloom the icons carry the motion, so the disc itself only settles slightly.
    private var entranceDiscScale: CGFloat {
        currentAppearance.entranceStyle == .bloom ? 0.96 : 0.85
    }

    public func animateOpen(
        motion: MotionStyle,
        duration: CFTimeInterval = 0.21,
        completion: @escaping @MainActor () -> Void
    ) {
        guard let rootLayer = rootContainer.layer else {
            completion()
            return
        }

        // Cancel any in-flight open/close animation and start smoothly from current presentation state.
        let startOpacity = rootLayer.presentation()?.opacity ?? rootLayer.opacity
        let startTransform = rootLayer.presentation()?.transform ?? rootLayer.transform
        let startScale = currentLayerScale(rootLayer)

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        rootLayer.removeAllAnimations()
        removeItemEntranceAnimations(in: activePageContainer)
        widgetWingView.removeEntranceAnimations()
        CATransaction.commit()
        refreshHoverFromCurrentMouseLocation()

        switch motion {
        case .disabled:
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            rootLayer.opacity = 1.0
            rootLayer.transform = CATransform3DIdentity
            CATransaction.commit()
            completion()
            return

        case .reduced:
            let fadeDuration = 0.11
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            CATransaction.setCompletionBlock {
                Task { @MainActor in completion() }
            }
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = startOpacity
            fade.toValue = Float(1.0)
            fade.duration = fadeDuration
            fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
            rootLayer.opacity = 1.0
            rootLayer.transform = CATransform3DIdentity
            rootLayer.add(fade, forKey: "orbital.open.fade")
            CATransaction.commit()
            return

        case .full:
            let isReversingClose = startOpacity > 0.05 && startScale > 0.1
            let fromTransform = isReversingClose
                ? startTransform
                : Self.scaleTransform(scale: entranceDiscScale, around: rootScaleAnchorPoint())
            let timing = CAMediaTimingFunction(controlPoints: 0.16, 1.0, 0.3, 1.0)
            // Re-opening during an exit animation just reverses the disc; only a fresh open blooms.
            let blooms = currentAppearance.entranceStyle == .bloom && !isReversingClose

            CATransaction.begin()
            CATransaction.setDisableActions(true)
            CATransaction.setCompletionBlock {
                Task { @MainActor in completion() }
            }

            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = startOpacity
            fade.toValue = Float(1.0)
            fade.duration = duration * 0.85
            fade.timingFunction = CAMediaTimingFunction(name: .easeOut)

            let scale = CABasicAnimation(keyPath: "transform")
            scale.fromValue = NSValue(caTransform3D: fromTransform)
            scale.toValue = NSValue(caTransform3D: CATransform3DIdentity)
            scale.duration = duration
            scale.timingFunction = timing

            rootLayer.opacity = 1.0
            rootLayer.transform = CATransform3DIdentity
            rootLayer.add(fade, forKey: "orbital.open.fade")
            rootLayer.add(scale, forKey: "orbital.open.scale")
            if blooms {
                addBloomAnimations(in: activePageContainer)
                if let wing = currentWingLayout {
                    widgetWingView.addBloomEntranceAnimations(side: wing.side)
                }
            }

            CATransaction.commit()
        }
    }

    /// Springs each icon outward from the disc centre to its slot, inner rings first and clockwise within a ring.
    /// Runs inside the caller's CATransaction, so the open completion waits for the last icon to settle.
    private func addBloomAnimations(in container: NSView) {
        guard let layout = currentLayout else { return }
        let itemViews = container.subviews.compactMap { $0 as? LauncherItemView }
        guard !itemViews.isEmpty else { return }
        let now = CACurrentMediaTime()
        let ringIndexByItem: [UUID: Int] = Dictionary(
            layout.rings.flatMap { ring in ring.items.map { ($0.itemID, ring.ringIndex) } },
            uniquingKeysWith: { first, _ in first }
        )

        for (order, itemView) in itemViews.enumerated() {
            guard let itemLayer = itemView.layer else { continue }
            let ringIndex = ringIndexByItem[itemView.itemLayout.itemID] ?? 0
            let delay = min(0.16, Double(ringIndex) * 0.045 + Double(order) * 0.008)
            let beginTime = itemLayer.convertTime(now, from: nil) + delay

            // Start partway back toward the centre, small, and transparent.
            let center = itemView.itemLayout.center
            let towardCenter = CGPoint(x: (layout.center.x - center.x) * 0.55, y: (layout.center.y - center.y) * 0.55)
            var start = CATransform3DMakeTranslation(towardCenter.x, towardCenter.y, 0)
            start = CATransform3DConcat(Self.centeredScaleTransform(scale: 0.35, size: itemView.bounds.size), start)

            let spring = CASpringAnimation(keyPath: "transform")
            spring.fromValue = NSValue(caTransform3D: start)
            spring.toValue = NSValue(caTransform3D: CATransform3DIdentity)
            spring.mass = 1.0
            spring.stiffness = 320
            spring.damping = 24
            spring.initialVelocity = 0
            spring.duration = min(0.6, spring.settlingDuration)
            spring.beginTime = beginTime
            spring.fillMode = .backwards

            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = Float(0.0)
            fade.toValue = Float(1.0)
            fade.duration = 0.16
            fade.beginTime = beginTime
            fade.fillMode = .backwards
            fade.timingFunction = CAMediaTimingFunction(name: .easeOut)

            itemLayer.add(spring, forKey: Self.bloomTransformKey)
            itemLayer.add(fade, forKey: Self.bloomOpacityKey)
        }
    }

    private static let bloomTransformKey = "orbital.open.radiate"
    private static let bloomOpacityKey = "orbital.open.radiate.fade"

    public func animateClose(
        motion: MotionStyle,
        duration: CFTimeInterval = 0.15,
        completion: @escaping @MainActor () -> Void
    ) {
        hideTooltip(animated: false)
        guard let rootLayer = rootContainer.layer else {
            completion()
            return
        }

        let startOpacity = rootLayer.presentation()?.opacity ?? rootLayer.opacity
        let startTransform = rootLayer.presentation()?.transform ?? rootLayer.transform

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        rootLayer.removeAllAnimations()
        CATransaction.commit()

        switch motion {
        case .disabled:
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            rootLayer.opacity = 0.0
            rootLayer.transform = CATransform3DIdentity
            CATransaction.commit()
            completion()
            return

        case .reduced:
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            CATransaction.setCompletionBlock {
                Task { @MainActor in completion() }
            }
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = startOpacity
            fade.toValue = Float(0.0)
            fade.duration = 0.09
            fade.timingFunction = CAMediaTimingFunction(name: .easeIn)
            rootLayer.opacity = 0.0
            rootLayer.add(fade, forKey: "orbital.close.fade")
            CATransaction.commit()
            return

        case .full:
            let timing = CAMediaTimingFunction(controlPoints: 0.4, 0.0, 1.0, 1.0)
            let targetTransform = Self.scaleTransform(scale: 0.88, around: rootScaleAnchorPoint())

            CATransaction.begin()
            CATransaction.setDisableActions(true)
            CATransaction.setCompletionBlock {
                Task { @MainActor in completion() }
            }

            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = startOpacity
            fade.toValue = Float(0.0)
            fade.duration = duration
            fade.timingFunction = timing

            let scale = CABasicAnimation(keyPath: "transform")
            scale.fromValue = NSValue(caTransform3D: startTransform)
            scale.toValue = NSValue(caTransform3D: targetTransform)
            scale.duration = duration
            scale.timingFunction = timing

            rootLayer.opacity = 0.0
            rootLayer.transform = targetTransform
            rootLayer.add(fade, forKey: "orbital.close.fade")
            rootLayer.add(scale, forKey: "orbital.close.scale")
            CATransaction.commit()
        }
    }

    public func animateFolderTransition(
        to layout: PageLayoutResult,
        page: OrbitalPage,
        appearance: AppearanceConfiguration,
        showTooltips: Bool,
        isAtRoot: Bool,
        direction: FolderTransitionDirection,
        motion: MotionStyle,
        iconCache: IconCache,
        applicationService: ApplicationService,
        shortcutService: ShortcutService = ShortcutService(),
        showShortcutDestinationsInTooltips: Bool = true,
        magneticSelection: Bool = true,
        breadcrumbTitle: String? = nil,
        widgets: WidgetConfiguration = .default,
        wingLayout: WidgetWingLayout? = nil,
        telemetry: SystemTelemetrySnapshot = .placeholder,
        duration: CFTimeInterval = 0.21,
        completion: @escaping @MainActor () -> Void
    ) {
        self.currentLayout = layout
        self.currentWingLayout = wingLayout
        self.showTooltips = showTooltips
        self.showShortcutDestinationsInTooltips = showShortcutDestinationsInTooltips
        self.isAtRoot = isAtRoot
        self.currentFolderTitle = isAtRoot ? nil : page.name
        self.breadcrumbTitle = breadcrumbTitle
        self.magneticSelection = magneticSelection
        searchQuery = ""

        hideTooltip(animated: false)
        applyThemeAndAccessibility(appearance: appearance)
        layoutBackdrop(for: layout, telemetry: telemetry)

        let outgoing = activePageContainer
        outgoing.isInteractive = false
        outgoingPageContainers.append(outgoing)
        // `layoutBackdrop` resized the root container to the incoming page; keep the outgoing page centered
        // on the same disc center instead of leaving it pinned to the top-left corner at its old size.
        let outgoingSize = outgoing.frame.size
        let center = discCenter(for: layout)
        outgoing.setFrameOrigin(CGPoint(
            x: (center.x - outgoingSize.width * 0.5).rounded(),
            y: (center.y - outgoingSize.height * 0.5).rounded()
        ))

        let incoming = buildPageContainer(
            layout: layout,
            page: page,
            appearance: appearance,
            iconCache: iconCache,
            applicationService: applicationService,
            shortcutService: shortcutService
        )
        activePageContainer = incoming
        rootContainer.addSubview(incoming, positioned: .above, relativeTo: outgoing)
        targetItemView?.setTargetState(.none)
        targetItemView = nil
        backgroundPressTarget = nil

        updateOverlays(layout: layout, page: page, isAtRoot: isAtRoot)
        refreshHoverFromCurrentMouseLocation()

        switch motion {
        case .disabled:
            clearOutgoingContainers()
            completion()
            return

        case .reduced:
            let d = 0.12
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            CATransaction.setCompletionBlock { [weak self, weak outgoing] in
                Task { @MainActor in
                    outgoing?.removeFromSuperview()
                    self?.outgoingPageContainers.removeAll { $0 === outgoing }
                    completion()
                }
            }

            let outFade = CABasicAnimation(keyPath: "opacity")
            outFade.fromValue = Float(1.0)
            outFade.toValue = Float(0.0)
            outFade.duration = d
            outgoing.layer?.opacity = 0.0
            outgoing.layer?.add(outFade, forKey: "orbital.folder.out.fade")

            let inFade = CABasicAnimation(keyPath: "opacity")
            inFade.fromValue = Float(0.0)
            inFade.toValue = Float(1.0)
            inFade.duration = d
            incoming.layer?.opacity = 1.0
            incoming.layer?.add(inFade, forKey: "orbital.folder.in.fade")
            CATransaction.commit()
            return

        case .full:
            let outScaleTarget: CGFloat = (direction == .forward) ? 0.80 : 1.16
            let inScaleStart: CGFloat = (direction == .forward) ? 1.14 : 0.84
            let outTargetTransform = Self.centeredScaleTransform(scale: outScaleTarget, size: outgoing.bounds.size)
            let inStartTransform = Self.centeredScaleTransform(scale: inScaleStart, size: incoming.bounds.size)
            let timing = CAMediaTimingFunction(controlPoints: 0.16, 1.0, 0.3, 1.0)

            CATransaction.begin()
            CATransaction.setDisableActions(true)
            CATransaction.setCompletionBlock { [weak self, weak outgoing] in
                Task { @MainActor in
                    outgoing?.removeFromSuperview()
                    self?.outgoingPageContainers.removeAll { $0 === outgoing }
                    completion()
                }
            }

            if let outLayer = outgoing.layer {
                let fade = CABasicAnimation(keyPath: "opacity")
                fade.fromValue = outLayer.presentation()?.opacity ?? 1.0
                fade.toValue = Float(0.0)
                fade.duration = duration * 0.85
                fade.timingFunction = CAMediaTimingFunction(name: .easeOut)

                let scale = CABasicAnimation(keyPath: "transform")
                scale.fromValue = NSValue(caTransform3D: outLayer.presentation()?.transform ?? CATransform3DIdentity)
                scale.toValue = NSValue(caTransform3D: outTargetTransform)
                scale.duration = duration
                scale.timingFunction = timing

                outLayer.opacity = 0.0
                outLayer.transform = outTargetTransform
                outLayer.add(fade, forKey: "orbital.folder.out.fade")
                outLayer.add(scale, forKey: "orbital.folder.out.scale")
            }

            if let inLayer = incoming.layer {
                let fade = CABasicAnimation(keyPath: "opacity")
                fade.fromValue = Float(0.0)
                fade.toValue = Float(1.0)
                fade.duration = duration * 0.9
                fade.timingFunction = CAMediaTimingFunction(name: .easeOut)

                let scale = CABasicAnimation(keyPath: "transform")
                scale.fromValue = NSValue(caTransform3D: inStartTransform)
                scale.toValue = NSValue(caTransform3D: CATransform3DIdentity)
                scale.duration = duration
                scale.timingFunction = timing

                inLayer.opacity = 1.0
                inLayer.transform = CATransform3DIdentity
                inLayer.add(fade, forKey: "orbital.folder.in.fade")
                inLayer.add(scale, forKey: "orbital.folder.in.scale")
            }

            CATransaction.commit()
        }
    }

    /// Resets layer transform/opacity cleanly when hidden.
    public func prepareForHiddenState() {
        widgetWingView.resetInteractionState()
        targetItemView?.setTargetState(.none)
        targetItemView = nil
        backgroundPressTarget = nil
        hideTooltip(animated: false)
        clearOutgoingContainers()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        rootContainer.layer?.removeAllAnimations()
        rootContainer.layer?.opacity = 0.0
        rootContainer.layer?.transform = CATransform3DIdentity
        CATransaction.commit()
    }

    // MARK: - Circular Hit Testing & Transparent Corner Click-Outside

    public override func hitTest(_ point: NSPoint) -> NSView? {
        guard let layout = currentLayout else { return super.hitTest(point) }
        let local = convert(point, from: superview)
        guard bounds.contains(local) else { return nil }
        // Layout geometry lives in root-container (page) coordinates.
        let pagePoint = rootContainer.convert(local, from: self)

        // Allow clicking the warning banner if shown
        if !warningBanner.isHidden, warningBanner.frame.contains(pagePoint) {
            return warningBanner.hitTest(pagePoint)
        }

        // Check silhouette: transparent outer corners AND the open center hole at Root dismiss on click.
        let holeRadius = innerHoleRadius(for: layout)
        if let wing = currentWingLayout {
            if !wing.contains(point: pagePoint, holeRadius: holeRadius, isAtRoot: isAtRoot) {
                return self
            }
        } else {
            let dist = hypot(pagePoint.x - layout.center.x, pagePoint.y - layout.center.y)
            if dist > layout.outerDiscRadius {
                return self
            }
            if isAtRoot && dist < holeRadius {
                return self
            }
        }

        return super.hitTest(point)
    }

    public override func mouseDown(with event: NSEvent) {
        guard let layout = currentLayout else { return }
        let pagePoint = rootContainer.convert(event.locationInWindow, from: nil)
        let holeRadius = innerHoleRadius(for: layout)
        if let wing = currentWingLayout {
            if !wing.contains(point: pagePoint, holeRadius: holeRadius, isAtRoot: isAtRoot) {
                onClickOutsideDisc?()
                return
            }
            if wing.isPointInWidgetArea(pagePoint) {
                return
            }
        } else {
            let dist = hypot(pagePoint.x - layout.center.x, pagePoint.y - layout.center.y)
            if dist > layout.outerDiscRadius || (isAtRoot && dist < holeRadius) {
                onClickOutsideDisc?()
                return
            }
        }
        // Magnetic selection: a click on the disc background presses the nearest (highlighted) item.
        if magneticSelection, let target = itemView(atPagePoint: pagePoint) {
            setTarget(target, source: .pointer)
            backgroundPressTarget = target
            target.setPressed(true)
        }
    }

    public override func mouseDragged(with event: NSEvent) {
        guard let pressed = backgroundPressTarget else { return }
        let stillOnTarget = itemView(atPagePoint: rootContainer.convert(event.locationInWindow, from: nil)) === pressed
        pressed.setPressed(stillOnTarget)
    }

    public override func mouseUp(with event: NSEvent) {
        guard let pressed = backgroundPressTarget else { return }
        backgroundPressTarget = nil
        pressed.setPressed(false)
        let releasedOnTarget = itemView(atPagePoint: rootContainer.convert(event.locationInWindow, from: nil)) === pressed
        if releasedOnTarget {
            onItemActivated?(pressed.itemLayout.item)
        }
    }

    public override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        guard let layout = currentLayout else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        rootContainer.setFrameOrigin(centeredRootOrigin(for: composedSize(for: layout)))
        CATransaction.commit()
    }

    private func centeredRootOrigin(for pageSize: CGSize) -> CGPoint {
        CGPoint(
            x: ((bounds.width - pageSize.width) * 0.5).rounded(),
            y: ((bounds.height - pageSize.height) * 0.5).rounded()
        )
    }

    /// Right-click on an item shows its context menu; right-click outside the disc dismisses.
    /// (Right-clicks on item views reach here through the responder chain.)
    public override func rightMouseDown(with event: NSEvent) {
        guard let layout = currentLayout else { return }
        let pagePoint = rootContainer.convert(event.locationInWindow, from: nil)
        let holeRadius = innerHoleRadius(for: layout)
        if let wing = currentWingLayout {
            if !wing.contains(point: pagePoint, holeRadius: holeRadius, isAtRoot: isAtRoot) {
                onClickOutsideDisc?()
                return
            }
            if wing.isPointInWidgetArea(pagePoint) {
                return
            }
        } else {
            let dist = hypot(pagePoint.x - layout.center.x, pagePoint.y - layout.center.y)
            if dist > layout.outerDiscRadius || (isAtRoot && dist < holeRadius) {
                onClickOutsideDisc?()
                return
            }
        }
        guard let target = itemView(atPagePoint: pagePoint),
              let menu = contextMenuProvider?(target.itemLayout.item) else {
            return
        }
        setTarget(target, source: .pointer)
        hideTooltip(animated: false)
        NSMenu.popUpContextMenu(menu, with: event, for: target)
    }

    // MARK: - Private Builders

    private func composedSize(for layout: PageLayoutResult) -> CGSize {
        currentWingLayout?.composedSize ?? layout.panelSize
    }

    private func discOrigin(for layout: PageLayoutResult) -> CGPoint {
        currentWingLayout?.discOrigin ?? .zero
    }

    private func discCenter(for layout: PageLayoutResult) -> CGPoint {
        currentWingLayout?.discCenter ?? layout.center
    }

    private func layoutBackdrop(for layout: PageLayoutResult, telemetry: SystemTelemetrySnapshot) {
        let size = composedSize(for: layout)
        let fullRect = CGRect(origin: .zero, size: size)
        let center = discCenter(for: layout)
        let holeRadius = innerHoleRadius(for: layout)

        CATransaction.begin()
        CATransaction.setDisableActions(true)

        rootContainer.layer?.transform = CATransform3DIdentity
        // The launcher surface is centered inside this view, which may be larger than the page while a folder
        // transition keeps the window at the larger of the two page sizes.
        rootContainer.frame = CGRect(origin: centeredRootOrigin(for: size), size: size)
        chromeOverlayView.frame = fullRect

        if let wing = currentWingLayout {
            let unifiedDonut = wing.donutSilhouettePath(holeRadius: holeRadius)
            shadowLayer.frame = fullRect
            shadowLayer.shadowPath = unifiedDonut

            backdropView.frame = fullRect
            backdropView.layer?.cornerRadius = 0
            backdropView.maskImage = unifiedMaskImage(for: wing, holeRadius: holeRadius, path: unifiedDonut)

            solidBackdropView.frame = fullRect
            solidBackdropView.layer?.cornerRadius = 0
            solidBackdropMaskLayer.frame = fullRect
            solidBackdropMaskLayer.path = unifiedDonut

            outerBorderLayer.frame = fullRect
            outerBorderLayer.path = wing.outerSilhouettePath(inset: 0.5)

            widgetWingView.frame = fullRect
            widgetWingView.isHidden = false
            widgetWingView.configure(
                wingLayout: wing,
                isDark: isEffectiveDarkAppearance(),
                accent: currentAppearance.accent.nsColor,
                motionStyle: AccessibilitySupport.effectiveMotionStyle(for: currentAppearance),
                snapshot: telemetry
            )
        } else {
            let discRect = CGRect(
                x: center.x - layout.outerDiscRadius,
                y: center.y - layout.outerDiscRadius,
                width: layout.outerDiscRadius * 2,
                height: layout.outerDiscRadius * 2
            )
            let localCenter = CGPoint(x: discRect.width * 0.5, y: discRect.height * 0.5)

            // Nonzero-winding donut shadowPath (outer CCW, inner CW) keeps the center hole transparent without a shadow blob.
            let donutShadowPath = CGMutablePath()
            donutShadowPath.addArc(center: localCenter, radius: layout.outerDiscRadius, startAngle: 0, endAngle: .pi * 2, clockwise: false)
            donutShadowPath.closeSubpath()
            donutShadowPath.addArc(center: localCenter, radius: holeRadius, startAngle: 0, endAngle: .pi * 2, clockwise: true)
            donutShadowPath.closeSubpath()

            shadowLayer.frame = discRect
            shadowLayer.shadowPath = donutShadowPath

            backdropView.frame = discRect
            backdropView.layer?.cornerRadius = 0
            backdropView.maskImage = donutMaskImage(outerDiameter: discRect.width, holeRadius: holeRadius)

            solidBackdropView.frame = discRect
            solidBackdropView.layer?.cornerRadius = 0
            let solidMaskPath = CGMutablePath()
            solidMaskPath.addEllipse(in: CGRect(origin: .zero, size: discRect.size))
            solidMaskPath.addEllipse(in: CGRect(
                x: localCenter.x - holeRadius,
                y: localCenter.y - holeRadius,
                width: holeRadius * 2,
                height: holeRadius * 2
            ))
            solidBackdropMaskLayer.frame = CGRect(origin: .zero, size: discRect.size)
            solidBackdropMaskLayer.path = solidMaskPath

            outerBorderLayer.frame = fullRect
            outerBorderLayer.path = CGPath(ellipseIn: discRect.insetBy(dx: 0.5, dy: 0.5), transform: nil)
            widgetWingView.isHidden = true
        }

        // Concentric ring guides (optional)
        let guidesPath = CGMutablePath()
        for ring in layout.rings where currentAppearance.showRingGuides {
            let r = ring.radius
            guidesPath.addEllipse(in: CGRect(
                x: center.x - r,
                y: center.y - r,
                width: r * 2,
                height: r * 2
            ))
        }
        ringGuidesLayer.frame = fullRect
        ringGuidesLayer.path = guidesPath

        let holeRect = CGRect(
            x: center.x - holeRadius,
            y: center.y - holeRadius,
            width: holeRadius * 2,
            height: holeRadius * 2
        )
        innerBorderLayer.frame = fullRect
        innerBorderLayer.path = CGPath(ellipseIn: holeRect.insetBy(dx: -0.5, dy: -0.5), transform: nil)

        CATransaction.commit()
    }

    private func buildPageContainer(
        layout: PageLayoutResult,
        page: OrbitalPage,
        appearance: AppearanceConfiguration,
        iconCache: IconCache,
        applicationService: ApplicationService,
        shortcutService: ShortcutService
    ) -> FlippedView {
        let container = FlippedView(frame: CGRect(origin: discOrigin(for: layout), size: layout.panelSize))
        container.wantsLayer = true
        container.layer?.masksToBounds = false

        let effectiveDark = isEffectiveDarkAppearance()
        let motion = AccessibilitySupport.effectiveMotionStyle(for: appearance)
        let accent = appearance.accent.nsColor
        let runningSnapshot = applicationService.runningApplicationsSnapshot()

        for ring in layout.rings {
            for itemLayout in ring.items {
                let iconImage: NSImage
                let isMissing: Bool
                let isRunning: Bool
                switch itemLayout.item.kind {
                case .application(let ref):
                    let resolution = applicationService.resolve(ref)
                    iconImage = iconCache.icon(for: ref, resolution: resolution)
                    isMissing = !resolution.isAvailable
                    isRunning = appearance.showRunningIndicators
                        && !isMissing
                        && runningSnapshot.isRunning(ref, resolvedURL: resolution.resolvedURL)
                case .shortcut(let ref):
                    let resolution = shortcutService.resolve(ref)
                    iconImage = iconCache.shortcutIcon(for: ref, resolution: resolution)
                    isMissing = !resolution.isAvailable
                    isRunning = false
                case .folder(let folderPage):
                    iconImage = iconCache.folderIcon(for: folderPage)
                    isMissing = false
                    isRunning = false
                }

                let itemView = LauncherItemView(
                    itemLayout: itemLayout,
                    icon: iconImage,
                    isMissing: isMissing,
                    isRunning: isRunning,
                    hoverScale: CGFloat(appearance.hoverScale),
                    motionStyle: motion,
                    isDark: effectiveDark,
                    accent: accent
                )
                itemView.onActivate = { [weak self] item in
                    self?.onItemActivated?(item)
                }
                container.addSubview(itemView)
            }
        }

        return container
    }

    private func updateOverlays(layout: PageLayoutResult, page: OrbitalPage, isAtRoot: Bool) {
        let motion = AccessibilitySupport.effectiveMotionStyle(for: currentAppearance)
        let origin = discOrigin(for: layout)
        let center = discCenter(for: layout)
        let centerControlRect = layout.centerControlFrame.offsetBy(dx: origin.x, dy: origin.y)

        if isAtRoot {
            // Keep the center completely open as a transparent hole at Root (clicking outside or in the hole dismisses).
            centerButton.isHidden = true
        } else {
            centerButton.isHidden = false
            centerButton.frame = centerControlRect
            centerButton.configure(
                isAtRoot: false,
                folderName: page.name,
                motionStyle: motion
            )
        }

        // Empty page state
        emptyStateStack.subviews.forEach { $0.removeFromSuperview() }
        if page.isEmpty {
            let label = NSTextField(labelWithString: isAtRoot ? "No items configured" : "Empty folder")
            label.font = NSFont.systemFont(ofSize: 12, weight: .medium)
            label.textColor = isEffectiveDarkAppearance() ? NSColor.white.withAlphaComponent(0.75) : NSColor.secondaryLabelColor
            label.alignment = .center
            label.sizeToFit()

            let editBtn = NSButton(title: "Edit Rings…", target: self, action: #selector(handleEditButtonClick))
            editBtn.bezelStyle = .rounded
            editBtn.controlSize = .small
            editBtn.sizeToFit()

            let stackW = max(label.frame.width, editBtn.frame.width) + 16
            let stackH = label.frame.height + editBtn.frame.height + 10
            let yPos = centerControlRect.minY - stackH - 12
            emptyStateStack.frame = CGRect(
                x: center.x - stackW * 0.5,
                y: max(origin.y + 18, yPos),
                width: stackW,
                height: stackH
            )
            label.frame = CGRect(x: (stackW - label.frame.width) * 0.5, y: 0, width: label.frame.width, height: label.frame.height)
            editBtn.frame = CGRect(x: (stackW - editBtn.frame.width) * 0.5, y: label.frame.height + 6, width: editBtn.frame.width, height: editBtn.frame.height)
            emptyStateStack.addSubview(label)
            emptyStateStack.addSubview(editBtn)
            emptyStateStack.isHidden = false
        } else {
            emptyStateStack.isHidden = true
        }

        // Non-fit warning banner (only shown when layout genuinely cannot fit even at minimum usable icon size)
        if case .cannotFit(let reason) = layout.fitStatus {
            warningBanner.configure(message: reason, isDark: isEffectiveDarkAppearance())
            let maxW = min(layout.panelSize.width - 24, 300)
            let bannerSize = warningBanner.fittingSize(maxWidth: maxW)
            warningBanner.frame = CGRect(
                x: center.x - bannerSize.width * 0.5,
                y: max(origin.y + 12, origin.y + layout.panelSize.height - bannerSize.height - 14),
                width: bannerSize.width,
                height: bannerSize.height
            )
            warningBanner.isHidden = false
        } else {
            warningBanner.isHidden = true
        }

        updateTitlePill()
    }

    @objc private func handleEditButtonClick() {
        onRequestEditSettings?()
    }

    // MARK: - Targeting (Pointer + Keyboard)
    //
    // One "target" item at a time: the item Return or a background click activates. The pointer targets the
    // item whose circular hit area contains it (or, with magnetic selection, the nearest item anywhere on the disc
    // annulus); the keyboard targets via arrows, Tab, or type-to-search. A single tracking area on this view drives
    // pointer targeting, avoiding the overlapping square tracking areas per item that double-highlighted dense rings.

    public override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = hoverTrackingArea {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        hoverTrackingArea = area
    }

    public override func mouseEntered(with event: NSEvent) {
        updateHover(atPagePoint: rootContainer.convert(event.locationInWindow, from: nil))
    }

    public override func mouseMoved(with event: NSEvent) {
        updateHover(atPagePoint: rootContainer.convert(event.locationInWindow, from: nil))
    }

    public override func mouseExited(with event: NSEvent) {
        if targetSource == .pointer {
            setTarget(nil, source: .pointer)
        }
    }

    /// Updates the pointer target for a point in page (root container) coordinates.
    func updateHover(atPagePoint pagePoint: CGPoint) {
        setTarget(itemView(atPagePoint: pagePoint), source: .pointer)
    }

    /// Re-evaluates hover for the current pointer position (e.g. after a page is rebuilt under a still cursor).
    private func refreshHoverFromCurrentMouseLocation() {
        guard let window, window.isVisible else { return }
        updateHover(atPagePoint: rootContainer.convert(window.mouseLocationOutsideOfEventStream, from: nil))
    }

    private var itemViews: [LauncherItemView] {
        activePageContainer.subviews.compactMap { $0 as? LauncherItemView }
    }

    private func itemView(atPagePoint pagePoint: CGPoint) -> LauncherItemView? {
        guard let layout = currentLayout else { return nil }
        if !warningBanner.isHidden, warningBanner.frame.contains(pagePoint) {
            return nil
        }
        if let wing = currentWingLayout, wing.isPointInWidgetArea(pagePoint) {
            return nil
        }
        let point = activePageContainer.convert(pagePoint, from: rootContainer)
        let center = discCenter(for: layout)
        let distanceFromCenter = hypot(pagePoint.x - center.x, pagePoint.y - center.y)
        let onDiscAnnulus = distanceFromCenter <= layout.outerDiscRadius
            && distanceFromCenter >= max(innerHoleRadius(for: layout), layout.centerControlFrame.width * 0.5)

        var best: (view: LauncherItemView, distance: CGFloat)?
        for itemView in itemViews {
            let center = CGPoint(x: itemView.frame.midX, y: itemView.frame.midY)
            let distance = hypot(point.x - center.x, point.y - center.y)
            let hitRadius = itemView.frame.width * 0.5
            // Magnetic: anywhere on the annulus within a generous radius; strict: inside the item's circle.
            let reach = (magneticSelection && onDiscAnnulus) ? hitRadius * 2.5 : hitRadius
            guard distance <= reach else { continue }
            if best == nil || distance < best!.distance {
                best = (itemView, distance)
            }
        }
        return best?.view
    }

    private func setTarget(_ newValue: LauncherItemView?, source: TargetSource) {
        // A still pointer must not steal the target back from the keyboard (e.g. after a page rebuild).
        if source == .pointer, targetSource == .keyboard, newValue == nil, targetItemView != nil {
            return
        }
        guard newValue !== targetItemView || source != targetSource else { return }
        targetItemView?.setTargetState(.none)
        targetItemView = newValue
        targetSource = source
        if let newValue {
            newValue.setTargetState(source == .keyboard ? .keyboardFocused : .hovered)
            showTooltip(for: newValue.itemLayout, isMissing: newValue.isMissing)
        } else {
            hideTooltip(animated: true)
        }
    }

    // MARK: - Keyboard Navigation & Type-to-Search

    /// Handles a key press while the launcher is key. Returns `false` for keys the panel should handle itself
    /// (Escape to close / Delete to go back when there is no search text, and ⌘ shortcuts).
    public func handleKeyDown(_ event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection([.command, .control, .option])
        if modifiers.contains(.command) { return false }

        switch Int(event.keyCode) {
        case 53: // Escape: clear the search first, then let the panel close
            guard !searchQuery.isEmpty else { return false }
            updateSearch("")
            return true
        case 51, 117: // Delete / Forward Delete: edit the search, otherwise go back a level
            guard !searchQuery.isEmpty else { return false }
            updateSearch(String(searchQuery.dropLast()))
            return true
        case 36, 76: // Return / Enter
            activateTarget()
            return true
        case 48: // Tab / Shift-Tab
            moveTargetSequentially(forward: !event.modifierFlags.contains(.shift))
            return true
        case 123:
            moveTarget(direction: CGVector(dx: -1, dy: 0))
            return true
        case 124:
            moveTarget(direction: CGVector(dx: 1, dy: 0))
            return true
        case 125:
            moveTarget(direction: CGVector(dx: 0, dy: 1)) // flipped coordinates: +y is down
            return true
        case 126:
            moveTarget(direction: CGVector(dx: 0, dy: -1))
            return true
        case 49 where searchQuery.isEmpty: // Space with no search text activates, like a button
            activateTarget()
            return true
        default:
            break
        }

        guard modifiers.isEmpty || modifiers == .option,
              let characters = event.characters, !characters.isEmpty,
              characters.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) }) else {
            // Swallow other keys quietly instead of beeping.
            return true
        }
        updateSearch(searchQuery + characters)
        return true
    }

    /// Applies a search query: dims non-matching items and keyboard-targets the best match.
    func updateSearch(_ query: String) {
        searchQuery = query
        let views = itemViews
        if query.isEmpty {
            views.forEach { $0.setDimmed(false) }
            if targetSource == .keyboard {
                setTarget(nil, source: .keyboard)
                targetSource = .pointer
            }
            updateTitlePill()
            return
        }
        let items = views.map(\.itemLayout.item)
        for (view, item) in zip(views, items) {
            view.setDimmed(LauncherSearch.matchScore(query: query, item: item) == nil)
        }
        if let best = LauncherSearch.bestMatchIndex(query: query, items: items) {
            setTarget(views[best], source: .keyboard)
        } else {
            setTarget(nil, source: .keyboard)
        }
        updateTitlePill()
    }

    private func activateTarget() {
        guard let target = targetItemView else {
            NSSound.beep()
            return
        }
        onItemActivated?(target.itemLayout.item)
    }

    /// Candidates for keyboard movement: search matches while searching, otherwise every item.
    private var navigableItemViews: [LauncherItemView] {
        let views = itemViews
        guard !searchQuery.isEmpty else { return views }
        return views.filter { !$0.isDimmed }
    }

    /// Tab order: inner ring first, clockwise from each ring's starting angle (the layout's order).
    private func moveTargetSequentially(forward: Bool) {
        let views = navigableItemViews
        guard !views.isEmpty else { return }
        let next: Int
        if let current = targetItemView, let index = views.firstIndex(where: { $0 === current }) {
            next = (index + (forward ? 1 : views.count - 1)) % views.count
        } else {
            next = forward ? 0 : views.count - 1
        }
        setTarget(views[next], source: .keyboard)
    }

    /// Spatial navigation: picks the item lying most directly in `direction` from the current target
    /// (or from the disc centre when nothing is targeted yet), favouring closer items.
    func moveTarget(direction: CGVector) {
        guard let layout = currentLayout else { return }
        let views = navigableItemViews
        guard !views.isEmpty else { return }
        let current = targetItemView.flatMap { target in views.contains { $0 === target } ? target : nil }
        let origin = current?.itemLayout.center ?? layout.center
        let length = hypot(direction.dx, direction.dy)
        guard length > 0 else { return }
        let unit = CGVector(dx: direction.dx / length, dy: direction.dy / length)

        var best: (view: LauncherItemView, score: CGFloat)?
        for view in views where view !== current {
            let center = view.itemLayout.center
            let offset = CGVector(dx: center.x - origin.x, dy: center.y - origin.y)
            let distance = hypot(offset.dx, offset.dy)
            guard distance > 0.5 else { continue }
            let cosine = (offset.dx * unit.dx + offset.dy * unit.dy) / distance
            guard cosine > 0.25 else { continue } // within ~75° of the requested direction
            let score = distance * (1 + 2.5 * (1 - cosine))
            if best == nil || score < best!.score {
                best = (view, score)
            }
        }
        if let best {
            setTarget(best.view, source: .keyboard)
        } else if current == nil, let first = views.first {
            setTarget(first, source: .keyboard)
        }
    }

    /// Updates the pill on the disc's top edge: the search query while searching, else the folder path.
    private func updateTitlePill() {
        guard let layout = currentLayout else { return }
        let text: String?
        let symbol: String?
        if !searchQuery.isEmpty {
            let hasMatch = itemViews.contains { !$0.isDimmed }
            text = hasMatch ? searchQuery : "No match for “\(searchQuery)”"
            symbol = "magnifyingglass"
        } else if !isAtRoot {
            text = breadcrumbTitle ?? currentFolderTitle
            symbol = "folder"
        } else {
            text = nil
            symbol = nil
        }

        guard let text else {
            titlePill.isHidden = true
            return
        }
        titlePill.setText(text, symbolName: symbol)
        let center = discCenter(for: layout)
        let size = titlePill.fittingPillSize(maxWidth: max(120, layout.outerDiscRadius * 1.4))
        titlePill.frame = CGRect(
            x: (center.x - size.width * 0.5).rounded(),
            y: (center.y - layout.outerDiscRadius - size.height * 0.5).rounded(),
            width: size.width,
            height: size.height
        )
        titlePill.isHidden = false
    }

    /// Item currently targeted by pointer or keyboard (exposed for tests).
    var hoveredItemIDForTesting: UUID? { targetItemView?.itemLayout.itemID }
    var targetIsKeyboardFocusedForTesting: Bool { targetItemView != nil && targetSource == .keyboard }
    var dimmedItemIDsForTesting: Set<UUID> { Set(itemViews.filter(\.isDimmed).map(\.itemLayout.itemID)) }
    var titlePillTextForTesting: String? { titlePill.isHidden ? nil : titlePill.text }
    var tooltipTextForTesting: String? { tooltipView.isHidden ? nil : tooltipView.text }
    var activePageContainerForTesting: NSView { activePageContainer }
    var outgoingPageContainersForTesting: [NSView] { outgoingPageContainers }
    var isWidgetWingVisibleForTesting: Bool { !widgetWingView.isHidden }
    var widgetWingViewForTesting: LauncherWidgetWingView { widgetWingView }
    var hasCachedWidgetMaskForTesting: Bool { unifiedMaskCache != nil }

    private func showTooltip(for itemLayout: ItemLayout, isMissing: Bool) {
        guard showTooltips, let layout = currentLayout else { return }
        let suffix: String
        if isMissing {
            suffix = " (Missing)"
        } else if case .folder(let page) = itemLayout.item.kind {
            let count = page.directItemCount
            suffix = count == 1 ? " · 1 item" : " · \(count) items"
        } else if case .shortcut(let shortcut) = itemLayout.item.kind, showShortcutDestinationsInTooltips {
            suffix = " · \(shortcut.compactDestination())"
        } else {
            suffix = ""
        }
        tooltipView.text = itemLayout.item.displayName + suffix
        let origin = discOrigin(for: layout)
        let fullSize = composedSize(for: layout)
        let pillSize = tooltipView.fittingPillSize(maxWidth: max(140, layout.panelSize.width - 28))

        // Position neatly above the hovered item (or below if near the top edge of the panel)
        var x = origin.x + itemLayout.center.x - pillSize.width * 0.5
        x = min(max(8, x), fullSize.width - pillSize.width - 8)
        let preferredY = origin.y + itemLayout.hitFrame.minY - pillSize.height - 8
        let y: CGFloat
        if preferredY >= 6 {
            y = preferredY
        } else {
            y = min(fullSize.height - pillSize.height - 6, origin.y + itemLayout.hitFrame.maxY + 8)
        }

        tooltipView.frame = CGRect(x: x.rounded(), y: y.rounded(), width: pillSize.width, height: pillSize.height)
        tooltipView.isHidden = false

        let motion = AccessibilitySupport.effectiveMotionStyle(for: currentAppearance)
        if motion == .disabled {
            tooltipView.alphaValue = 1.0
        } else {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.09
                ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                tooltipView.animator().alphaValue = 1.0
            }
        }
    }

    private func hideTooltip(animated: Bool) {
        guard !tooltipView.isHidden else { return }
        if !animated || AccessibilitySupport.effectiveMotionStyle(for: currentAppearance) == .disabled {
            tooltipView.alphaValue = 0
            tooltipView.isHidden = true
            return
        }
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.07
            tooltipView.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            Task { @MainActor in
                if let self, self.tooltipView.alphaValue < 0.05 {
                    self.tooltipView.isHidden = true
                }
            }
        })
    }

    private func clearOutgoingContainers() {
        for view in outgoingPageContainers {
            view.layer?.removeAllAnimations()
            view.removeFromSuperview()
        }
        outgoingPageContainers.removeAll()
    }

    private func removeItemEntranceAnimations(in container: NSView) {
        for subview in container.subviews {
            subview.layer?.removeAnimation(forKey: Self.bloomTransformKey)
            subview.layer?.removeAnimation(forKey: Self.bloomOpacityKey)
        }
    }

    /// Pure centered scale transform keeping AppKit's native (0, 0) layer anchorPoint untouched
    /// so NSView layout never fights layer.position or causes drift/jumping.
    static func centeredScaleTransform(scale: CGFloat, size: CGSize) -> CATransform3D {
        scaleTransform(scale: scale, around: CGPoint(x: size.width * 0.5, y: size.height * 0.5))
    }

    static func scaleTransform(scale: CGFloat, around anchor: CGPoint) -> CATransform3D {
        if abs(scale - 1.0) < 0.0001 { return CATransform3DIdentity }
        var t = CATransform3DIdentity
        t = CATransform3DTranslate(t, anchor.x, anchor.y, 0)
        t = CATransform3DScale(t, scale, scale, 1.0)
        t = CATransform3DTranslate(t, -anchor.x, -anchor.y, 0)
        return t
    }

    private func rootScaleAnchorPoint() -> CGPoint {
        if let wing = currentWingLayout {
            return wing.discCenter
        }
        return CGPoint(x: rootContainer.bounds.width * 0.5, y: rootContainer.bounds.height * 0.5)
    }

    private func currentLayerScale(_ layer: CALayer) -> CGFloat {
        let t = layer.presentation()?.transform ?? layer.transform
        return CGFloat(sqrt(t.m11 * t.m11 + t.m12 * t.m12))
    }

    private func isEffectiveDarkAppearance() -> Bool {
        switch currentAppearance.theme {
        case .dark: return true
        case .light: return false
        case .adaptive:
            let best = NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua])
            return best == .darkAqua
        }
    }

    private func innerHoleRadius(for layout: PageLayoutResult) -> CGFloat {
        let centerR = layout.centerControlFrame.width * 0.5
        if let firstRing = layout.rings.first {
            let maxSafe = max(centerR * 0.85, firstRing.innerBoundRadius - 8)
            return min(maxSafe, centerR + 12)
        }
        return centerR + 6
    }

    /// Generates an anti-aliased circular donut alpha mask image for `NSVisualEffectView.maskImage`
    /// so macOS WindowServer clips behind-window translucency cleanly to the ring with a transparent center hole.
    static func makeDonutMaskImage(outerDiameter: CGFloat, holeRadius: CGFloat, scale: CGFloat) -> NSImage {
        let side = max(4, ceil(outerDiameter))
        let rect = CGRect(x: 0, y: 0, width: side, height: side)
        let path = CGMutablePath()
        path.addEllipse(in: rect)
        let holeDiameter = min(side - 4, max(0, holeRadius * 2))
        if holeDiameter > 2 {
            path.addEllipse(in: CGRect(
                x: (side - holeDiameter) * 0.5,
                y: (side - holeDiameter) * 0.5,
                width: holeDiameter,
                height: holeDiameter
            ))
        }
        return AlphaMask.image(size: rect.size, scale: scale, path: path)
    }

    private struct UnifiedMaskKey: Equatable {
        let wing: WidgetWingLayout
        let holeRadius: CGFloat
        let scale: CGFloat
    }

    private struct DonutMaskKey: Equatable {
        let outerDiameter: CGFloat
        let holeRadius: CGFloat
        let scale: CGFloat
    }

    /// Releases cached rasterised masks (re-rendered on the next open).
    public func purgeRenderCaches() {
        unifiedMaskCache = nil
        donutMaskCache = nil
    }

    private func unifiedMaskImage(for wing: WidgetWingLayout, holeRadius: CGFloat, path: CGPath) -> NSImage {
        let key = UnifiedMaskKey(wing: wing, holeRadius: holeRadius, scale: AlphaMask.renderScale)
        if let cached = unifiedMaskCache, cached.key == key {
            return cached.image
        }
        let image = Self.makeUnifiedMaskImage(size: wing.composedSize, flippedPath: path, scale: key.scale)
        unifiedMaskCache = (key, image)
        return image
    }

    private func donutMaskImage(outerDiameter: CGFloat, holeRadius: CGFloat) -> NSImage {
        let key = DonutMaskKey(outerDiameter: outerDiameter, holeRadius: holeRadius, scale: AlphaMask.renderScale)
        if let cached = donutMaskCache, cached.key == key {
            return cached.image
        }
        let image = Self.makeDonutMaskImage(outerDiameter: outerDiameter, holeRadius: holeRadius, scale: key.scale)
        donutMaskCache = (key, image)
        return image
    }

    /// Generates an anti-aliased alpha mask image for `NSVisualEffectView.maskImage` from a flipped `CGPath`,
    /// so behind-window vibrancy clips pixel-accurately to the unified ring + widget wing silhouette.
    static func makeUnifiedMaskImage(size: CGSize, flippedPath: CGPath, scale: CGFloat) -> NSImage {
        let w = max(4, ceil(size.width))
        let h = max(4, ceil(size.height))
        // The silhouette path is in flipped (top-left origin) coordinates; the bitmap is bottom-left.
        var unflip = CGAffineTransform(translationX: 0, y: h).scaledBy(x: 1, y: -1)
        let path = flippedPath.copy(using: &unflip) ?? flippedPath
        return AlphaMask.image(size: CGSize(width: w, height: h), scale: scale, path: path)
    }
}

// MARK: - Supporting AppKit Subviews

@MainActor
private final class FlippedView: NSView {
    var isInteractive: Bool = true
    override var isFlipped: Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard isInteractive else { return nil }
        return super.hitTest(point)
    }
}

@MainActor
private final class LauncherItemView: NSView {
    enum TargetState {
        case none
        case hovered
        case keyboardFocused
    }

    var onActivate: ((OrbitalItem) -> Void)?

    let itemLayout: ItemLayout
    let isMissing: Bool
    private(set) var isDimmed = false
    private let hoverScale: CGFloat
    private let motionStyle: MotionStyle
    private let isDark: Bool
    private let isRunning: Bool

    private let highlightLayer = CALayer()
    private let focusRingLayer = CALayer()
    private let runningDotLayer = CALayer()
    /// The icon is drawn by a plain layer, not an `NSImageView`: every `NSControl` that joins the window
    /// makes AppKit register a key-value dependency on the long-lived container that is never removed, so
    /// rebuilding pages (every open and folder transition) slowly accumulated memory.
    private let iconLayer = CALayer()
    private let icon: NSImage
    private var targetState: TargetState = .none
    private var isPressed = false
    /// True between a mouseDown on this item and the matching mouseUp.
    private var isTrackingPress = false

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    init(
        itemLayout: ItemLayout,
        icon: NSImage,
        isMissing: Bool,
        isRunning: Bool,
        hoverScale: CGFloat,
        motionStyle: MotionStyle,
        isDark: Bool,
        accent: NSColor
    ) {
        self.itemLayout = itemLayout
        self.hoverScale = hoverScale
        self.motionStyle = motionStyle
        self.isDark = isDark
        self.isMissing = isMissing
        self.isRunning = isRunning
        self.icon = icon
        super.init(frame: itemLayout.hitFrame)

        wantsLayer = true
        layer?.masksToBounds = false

        highlightLayer.frame = bounds
        highlightLayer.cornerRadius = bounds.width * 0.5
        highlightLayer.backgroundColor = LauncherPalette.hoverFill(accent: accent, isDark: isDark).cgColor
        highlightLayer.borderColor = LauncherPalette.hoverBorder(accent: accent, isDark: isDark).cgColor
        highlightLayer.borderWidth = 1.0
        highlightLayer.opacity = 0.0
        layer?.addSublayer(highlightLayer)

        // Keyboard focus ring: a crisp accent ring just outside the highlight.
        focusRingLayer.frame = bounds.insetBy(dx: -2.5, dy: -2.5)
        focusRingLayer.cornerRadius = focusRingLayer.frame.width * 0.5
        focusRingLayer.borderColor = LauncherPalette.focusRing(accent: accent).cgColor
        focusRingLayer.borderWidth = 2.0
        focusRingLayer.opacity = 0.0
        layer?.addSublayer(focusRingLayer)

        let iconSize = itemLayout.iconFrame.size
        let iconFrame = CGRect(
            x: (bounds.width - iconSize.width) * 0.5,
            y: (bounds.height - iconSize.height) * 0.5,
            width: iconSize.width,
            height: iconSize.height
        )
        iconLayer.frame = iconFrame
        iconLayer.contentsGravity = .resizeAspect
        iconLayer.actions = ["contents": NSNull(), "contentsScale": NSNull()]
        if isMissing {
            iconLayer.opacity = 0.72
        }
        updateIconContents()
        layer?.addSublayer(iconLayer)

        if isRunning {
            let dotSize = max(4.0, min(5.5, iconSize.height * 0.095))
            runningDotLayer.frame = CGRect(
                x: (bounds.width - dotSize) * 0.5,
                y: iconFrame.maxY + 2.0,
                width: dotSize,
                height: dotSize
            )
            runningDotLayer.cornerRadius = dotSize * 0.5
            runningDotLayer.backgroundColor = (isDark
                ? NSColor.white.withAlphaComponent(0.92)
                : NSColor(white: 0.14, alpha: 0.85)).cgColor
            runningDotLayer.shadowColor = (isDark ? NSColor.black : NSColor.white).cgColor
            runningDotLayer.shadowOpacity = isDark ? 0.55 : 0.45
            runningDotLayer.shadowRadius = 1.5
            runningDotLayer.shadowOffset = .zero
            layer?.addSublayer(runningDotLayer)
        }

        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(accessibilityDescriptionString())
        switch itemLayout.item.kind {
        case .folder:
            setAccessibilityHelp("Opens virtual folder")
        case .application:
            setAccessibilityHelp("Launches application")
        case .shortcut(let shortcut):
            setAccessibilityHelp(shortcut.targetKind == .url ? "Opens shortcut link" : "Opens file or folder shortcut")
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        return containsInCircle(local) ? self : nil
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        updateIconContents()
    }

    /// Picks the icon representation for the current display scale (Retina / non-Retina, mixed-DPI setups).
    private func updateIconContents() {
        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        let contentsScale = icon.recommendedLayerContentsScale(scale)
        guard iconLayer.contents == nil || iconLayer.contentsScale != contentsScale else { return }
        iconLayer.contentsScale = contentsScale
        iconLayer.contents = icon.layerContents(forContentsScale: contentsScale)
    }

    var iconLayerForTesting: CALayer { iconLayer }

    /// Hover / keyboard focus is driven by the parent radial view.
    func setTargetState(_ newState: TargetState) {
        guard newState != targetState else { return }
        targetState = newState
        if newState == .none {
            isPressed = false
        }
        updateScaleAndHighlight()
    }

    /// Pressed appearance, also driven by the radial view for magnetic background clicks.
    func setPressed(_ pressed: Bool) {
        guard pressed != isPressed else { return }
        isPressed = pressed
        updateScaleAndHighlight()
    }

    /// Dims items that don't match the current type-to-search query.
    func setDimmed(_ dimmed: Bool) {
        guard dimmed != isDimmed else { return }
        isDimmed = dimmed
        let target: CGFloat = dimmed ? 0.22 : 1.0
        if motionStyle == .disabled {
            alphaValue = target
        } else {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.12
                animator().alphaValue = target
            }
        }
    }

    override func mouseDown(with event: NSEvent) {
        isTrackingPress = true
        setPressed(true)
    }

    override func mouseDragged(with event: NSEvent) {
        guard isTrackingPress else { return }
        setPressed(containsInCircle(convert(event.locationInWindow, from: nil)))
    }

    override func mouseUp(with event: NSEvent) {
        let inside = containsInCircle(convert(event.locationInWindow, from: nil))
        let wasTracking = isTrackingPress
        isTrackingPress = false
        setPressed(false)
        if wasTracking && inside {
            onActivate?(itemLayout.item)
        }
    }

    private func containsInCircle(_ local: CGPoint) -> Bool {
        let r = bounds.width * 0.5
        return hypot(local.x - r, local.y - r) <= r
    }

    override func accessibilityPerformPress() -> Bool {
        onActivate?(itemLayout.item)
        return true
    }

    private func updateScaleAndHighlight() {
        guard let layer else { return }

        let isTargeted = targetState != .none
        let targetScale: CGFloat
        let targetHighlight: Float
        let duration: CFTimeInterval

        if isPressed {
            targetScale = motionStyle == .full ? 0.94 : 1.0
            targetHighlight = 1.0
            duration = 0.08
        } else if isTargeted {
            targetScale = motionStyle == .full ? hoverScale : 1.0
            targetHighlight = 0.92
            duration = 0.10
        } else {
            targetScale = 1.0
            targetHighlight = 0.0
            duration = 0.11
        }
        let targetFocusRing: Float = targetState == .keyboardFocused ? 1.0 : 0.0

        let targetTransform = LauncherRadialView.centeredScaleTransform(scale: targetScale, size: bounds.size)

        if motionStyle == .disabled {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            layer.transform = targetTransform
            highlightLayer.opacity = targetHighlight
            focusRingLayer.opacity = targetFocusRing
            CATransaction.commit()
            return
        }

        let currentTransform = layer.presentation()?.transform ?? layer.transform
        let scaleAnim = CABasicAnimation(keyPath: "transform")
        scaleAnim.fromValue = NSValue(caTransform3D: currentTransform)
        scaleAnim.toValue = NSValue(caTransform3D: targetTransform)
        scaleAnim.duration = duration
        scaleAnim.timingFunction = CAMediaTimingFunction(name: .easeOut)

        let hiAnim = CABasicAnimation(keyPath: "opacity")
        hiAnim.fromValue = highlightLayer.presentation()?.opacity ?? highlightLayer.opacity
        hiAnim.toValue = targetHighlight
        hiAnim.duration = duration
        hiAnim.timingFunction = CAMediaTimingFunction(name: .easeOut)

        let ringAnim = CABasicAnimation(keyPath: "opacity")
        ringAnim.fromValue = focusRingLayer.presentation()?.opacity ?? focusRingLayer.opacity
        ringAnim.toValue = targetFocusRing
        ringAnim.duration = duration
        ringAnim.timingFunction = CAMediaTimingFunction(name: .easeOut)

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.transform = targetTransform
        layer.add(scaleAnim, forKey: "orbital.item.scale")
        highlightLayer.opacity = targetHighlight
        highlightLayer.add(hiAnim, forKey: "orbital.item.highlight")
        focusRingLayer.opacity = targetFocusRing
        focusRingLayer.add(ringAnim, forKey: "orbital.item.focus")
        CATransaction.commit()
    }

    private func accessibilityDescriptionString() -> String {
        switch itemLayout.item.kind {
        case .application(let app):
            if isMissing { return "\(app.name), missing application" }
            return isRunning ? "\(app.name), running" : app.name
        case .shortcut(let shortcut):
            if isMissing { return "\(shortcut.name), missing shortcut" }
            return shortcut.targetKind == .url
                ? "\(shortcut.name), link shortcut, \(shortcut.compactDestination())"
                : "\(shortcut.name), file shortcut"
        case .folder(let page):
            let count = page.directItemCount
            let suffix = count == 1 ? "1 item" : "\(count) items"
            return "\(page.name), folder, \(suffix)"
        }
    }
}

@MainActor
private final class LauncherCenterButton: NSView {
    var onClick: (() -> Void)?

    private let buttonBackdropView = NSVisualEffectView()
    private let circleLayer = CALayer()
    private let symbolView = NSImageView()
    private var trackingArea: NSTrackingArea?
    /// Rendered once per size and scale; `layout()` can run many times while the launcher is open.
    private var circleMask: (diameter: CGFloat, scale: CGFloat, image: NSImage)?
    private var isHovered = false
    private var isPressed = false
    private var isDark = true
    private var reduceTransparency = false
    private var backdropOpacity: CGFloat = 0.92
    private var motionStyle: MotionStyle = .full

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.masksToBounds = false

        buttonBackdropView.blendingMode = .behindWindow
        buttonBackdropView.material = .hudWindow
        buttonBackdropView.state = .active
        buttonBackdropView.wantsLayer = true
        addSubview(buttonBackdropView)

        layer?.addSublayer(circleLayer)

        symbolView.imageScaling = .scaleProportionallyDown
        addSubview(symbolView)

        setAccessibilityElement(true)
        setAccessibilityRole(.button)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func applyStyle(isDark: Bool, reduceTransparency: Bool, opacity: CGFloat) {
        self.isDark = isDark
        self.reduceTransparency = reduceTransparency
        self.backdropOpacity = opacity
        refreshAppearance()
    }

    func configure(isAtRoot: Bool, folderName: String?, motionStyle: MotionStyle) {
        self.motionStyle = motionStyle
        let symName = isAtRoot ? "xmark" : "chevron.backward"
        let cfg = NSImage.SymbolConfiguration(pointSize: max(14, bounds.width * 0.34), weight: .semibold)
        let img = NSImage(systemSymbolName: symName, accessibilityDescription: nil)?.withSymbolConfiguration(cfg)

        if motionStyle != .disabled {
            let transition = CATransition()
            transition.type = .fade
            transition.duration = 0.14
            symbolView.layer?.add(transition, forKey: "orbital.center.fade")
        }
        symbolView.image = img

        if isAtRoot {
            setAccessibilityLabel("Close Orbital")
            toolTip = "Close Orbital (Esc)"
        } else {
            let title = folderName ?? "Folder"
            setAccessibilityLabel("Back from \(title)")
            toolTip = "Back from \(title)"
        }
        layoutLayers()
        refreshAppearance()
    }

    override func layout() {
        super.layout()
        layoutLayers()
    }

    private func layoutLayers() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        buttonBackdropView.frame = bounds
        let scale = AlphaMask.renderScale
        if circleMask?.diameter != bounds.width || circleMask?.scale != scale {
            let mask = Self.makeCircleMask(diameter: bounds.width, scale: scale)
            circleMask = (bounds.width, scale, mask)
            buttonBackdropView.maskImage = mask
        }
        circleLayer.frame = bounds
        circleLayer.cornerRadius = bounds.width * 0.5
        let symDim = bounds.width * 0.52
        symbolView.frame = CGRect(
            x: (bounds.width - symDim) * 0.5,
            y: (bounds.height - symDim) * 0.5,
            width: symDim,
            height: symDim
        )
        CATransaction.commit()
    }

    private func refreshAppearance() {
        buttonBackdropView.isHidden = reduceTransparency
        buttonBackdropView.appearance = NSAppearance(named: isDark ? .darkAqua : .aqua)
        buttonBackdropView.material = isDark ? .hudWindow : .popover
        buttonBackdropView.alphaValue = backdropOpacity

        let overlayBg: NSColor
        if reduceTransparency {
            let base = isDark ? (isHovered ? 0.22 : 0.14) : (isHovered ? 0.90 : 0.96)
            overlayBg = NSColor(white: base, alpha: 1.0)
        } else {
            overlayBg = isDark
                ? NSColor.white.withAlphaComponent(isHovered ? 0.12 : 0.0)
                : NSColor.black.withAlphaComponent(isHovered ? 0.08 : 0.0)
        }

        circleLayer.backgroundColor = overlayBg.cgColor
        circleLayer.borderWidth = 1.0
        circleLayer.borderColor = (isDark
            ? NSColor.white.withAlphaComponent(isHovered ? 0.28 : 0.18)
            : NSColor.black.withAlphaComponent(isHovered ? 0.20 : 0.12)).cgColor
        symbolView.contentTintColor = isDark ? NSColor.white.withAlphaComponent(0.92) : NSColor.labelColor
    }

    private static func makeCircleMask(diameter: CGFloat, scale: CGFloat) -> NSImage {
        let side = max(2, ceil(diameter))
        let rect = CGRect(x: 0, y: 0, width: side, height: side)
        return AlphaMask.image(size: rect.size, scale: scale, path: CGPath(ellipseIn: rect, transform: nil))
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingArea { removeTrackingArea(existing) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(area)
        trackingArea = area
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        let r = bounds.width * 0.5
        return hypot(local.x - r, local.y - r) <= r ? self : nil
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        refreshAppearance()
        animateScale(to: motionStyle == .full ? 1.08 : 1.0, duration: 0.09)
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        isPressed = false
        refreshAppearance()
        animateScale(to: 1.0, duration: 0.10)
    }

    override func mouseDown(with event: NSEvent) {
        isPressed = true
        animateScale(to: motionStyle == .full ? 0.93 : 1.0, duration: 0.07)
    }

    override func mouseUp(with event: NSEvent) {
        let local = convert(event.locationInWindow, from: nil)
        let r = bounds.width * 0.5
        let inside = hypot(local.x - r, local.y - r) <= r
        let wasPressed = isPressed
        isPressed = false
        animateScale(to: (isHovered && motionStyle == .full) ? 1.08 : 1.0, duration: 0.08)
        if wasPressed && inside {
            onClick?()
        }
    }

    override func accessibilityPerformPress() -> Bool {
        onClick?()
        return true
    }

    private func animateScale(to target: CGFloat, duration: CFTimeInterval) {
        guard let layer else { return }
        let targetTransform = LauncherRadialView.centeredScaleTransform(scale: target, size: bounds.size)
        if motionStyle == .disabled {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            layer.transform = targetTransform
            CATransaction.commit()
            return
        }
        let currentTransform = layer.presentation()?.transform ?? layer.transform
        let anim = CABasicAnimation(keyPath: "transform")
        anim.fromValue = NSValue(caTransform3D: currentTransform)
        anim.toValue = NSValue(caTransform3D: targetTransform)
        anim.duration = duration
        anim.timingFunction = CAMediaTimingFunction(name: .easeOut)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.transform = targetTransform
        layer.add(anim, forKey: "orbital.center.scale")
        CATransaction.commit()
    }
}

@MainActor
private final class PillLabelView: NSView {
    private let textField = NSTextField(labelWithString: "")
    private let symbolView = NSImageView()
    private var symbolName: String?

    /// Decorative pills let clicks fall through to whatever is underneath.
    var ignoresHitTesting = false

    var text: String = "" {
        didSet {
            textField.stringValue = text
            needsLayout = true
        }
    }

    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        textField.font = NSFont.systemFont(ofSize: 11.5, weight: .medium)
        textField.lineBreakMode = .byTruncatingTail
        textField.alignment = .center
        addSubview(textField)
        symbolView.imageScaling = .scaleProportionallyDown
        symbolView.isHidden = true
        addSubview(symbolView)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        ignoresHitTesting ? nil : super.hitTest(point)
    }

    /// Sets the text with an optional leading SF Symbol.
    func setText(_ newText: String, symbolName newSymbol: String?) {
        text = newText
        guard newSymbol != symbolName else { return }
        symbolName = newSymbol
        if let newSymbol {
            let config = NSImage.SymbolConfiguration(pointSize: 10.5, weight: .semibold)
            symbolView.image = NSImage(systemSymbolName: newSymbol, accessibilityDescription: nil)?.withSymbolConfiguration(config)
            symbolView.isHidden = false
        } else {
            symbolView.image = nil
            symbolView.isHidden = true
        }
        needsLayout = true
    }

    func applyStyle(isDark: Bool, prominent: Bool) {
        let bg: NSColor
        let fg: NSColor
        if prominent {
            bg = isDark ? NSColor(white: 0.08, alpha: 0.88) : NSColor(white: 0.14, alpha: 0.88)
            fg = .white
        } else {
            // Straddles the disc edge, so it needs to read clearly over any desktop.
            bg = isDark ? NSColor(white: 0.17, alpha: 0.95) : NSColor(white: 0.985, alpha: 0.95)
            fg = isDark ? NSColor.white.withAlphaComponent(0.92) : NSColor.labelColor
            layer?.shadowColor = NSColor.black.cgColor
            layer?.shadowOpacity = isDark ? 0.35 : 0.14
            layer?.shadowRadius = 4
            layer?.shadowOffset = CGSize(width: 0, height: -1)
        }
        layer?.backgroundColor = bg.cgColor
        layer?.borderColor = (isDark ? NSColor.white.withAlphaComponent(0.18) : NSColor.black.withAlphaComponent(0.10)).cgColor
        layer?.borderWidth = 0.75
        textField.textColor = fg
        symbolView.contentTintColor = fg.withAlphaComponent(0.8)
    }

    private var symbolWidth: CGFloat { symbolView.isHidden ? 0 : 12 }
    private var symbolGap: CGFloat { symbolView.isHidden ? 0 : 5 }

    func fittingPillSize(maxWidth: CGFloat) -> CGSize {
        textField.sizeToFit()
        let w = min(maxWidth, ceil(textField.frame.width) + 18 + symbolWidth + symbolGap)
        let h = ceil(textField.frame.height) + 8
        return CGSize(width: w, height: h)
    }

    override func layout() {
        super.layout()
        layer?.cornerRadius = bounds.height * 0.5
        let textHeight = textField.fittingSize.height
        let leading: CGFloat = 9
        if !symbolView.isHidden {
            symbolView.frame = CGRect(x: leading, y: (bounds.height - 12) * 0.5, width: symbolWidth, height: 12)
        }
        let textX = leading + symbolWidth + symbolGap
        textField.frame = CGRect(
            x: textX,
            y: (bounds.height - textHeight) * 0.5,
            width: max(0, bounds.width - textX - leading),
            height: textHeight
        )
    }
}

@MainActor
private final class WarningPillView: NSView {
    var onEditClicked: (() -> Void)?

    private let label = NSTextField(wrappingLabelWithString: "")
    private let editButton = NSButton(title: "Edit Layout…", target: nil, action: nil)

    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 12
        layer?.borderWidth = 1.0

        label.font = NSFont.systemFont(ofSize: 11, weight: .medium)
        label.maximumNumberOfLines = 3
        addSubview(label)

        editButton.target = self
        editButton.action = #selector(didTapEdit)
        editButton.bezelStyle = .rounded
        editButton.controlSize = .small
        addSubview(editButton)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(message: String, isDark: Bool) {
        label.stringValue = message
        label.textColor = isDark ? NSColor.white : NSColor.labelColor
        layer?.backgroundColor = (isDark
            ? NSColor(red: 0.25, green: 0.16, blue: 0.05, alpha: 0.94)
            : NSColor(red: 1.0, green: 0.95, blue: 0.85, alpha: 0.96)).cgColor
        layer?.borderColor = NSColor.systemOrange.withAlphaComponent(0.8).cgColor
    }

    func fittingSize(maxWidth: CGFloat) -> CGSize {
        editButton.sizeToFit()
        let innerW = max(120, maxWidth - 20)
        label.preferredMaxLayoutWidth = innerW
        let labelSize = label.fittingSize
        let h = labelSize.height + editButton.frame.height + 22
        return CGSize(width: maxWidth, height: ceil(h))
    }

    override func layout() {
        super.layout()
        let innerW = max(80, bounds.width - 20)
        label.preferredMaxLayoutWidth = innerW
        let labelH = label.fittingSize.height
        label.frame = CGRect(x: 10, y: 8, width: innerW, height: labelH)
        editButton.sizeToFit()
        editButton.frame = CGRect(
            x: bounds.width - editButton.frame.width - 10,
            y: label.frame.maxY + 6,
            width: editButton.frame.width,
            height: editButton.frame.height
        )
    }

    @objc private func didTapEdit() {
        onEditClicked?()
    }
}
