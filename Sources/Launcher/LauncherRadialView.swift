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

    private var currentLayout: PageLayoutResult?
    private var currentAppearance: AppearanceConfiguration = .default
    private var showTooltips: Bool = true
    private var isAtRoot: Bool = true
    private var currentFolderTitle: String?

    // Stable layered hierarchy inside the panel
    private let rootContainer = FlippedView()
    private let shadowLayer = CALayer()
    private let backdropView = NSVisualEffectView()
    private let solidBackdropView = FlippedView()
    private let ringGuidesLayer = CAShapeLayer()
    private let outerBorderLayer = CAShapeLayer()
    private let innerBorderLayer = CAShapeLayer()
    private let solidBackdropMaskLayer = CAShapeLayer()
    private var activePageContainer = FlippedView()
    private var outgoingPageContainers: [NSView] = []
    private let centerButton = LauncherCenterButton()
    private let tooltipView = PillLabelView()
    private let emptyStateStack = FlippedView()
    private let warningBanner = WarningPillView()

    public override var isFlipped: Bool { true }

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

        // Subtle concentric ring guide tracks and circular edge hairlines (outer + inner hole rim)
        ringGuidesLayer.fillColor = nil
        ringGuidesLayer.lineWidth = 1.0
        rootContainer.layer?.addSublayer(ringGuidesLayer)

        outerBorderLayer.fillColor = nil
        outerBorderLayer.lineWidth = 1.0
        rootContainer.layer?.addSublayer(outerBorderLayer)

        innerBorderLayer.fillColor = nil
        innerBorderLayer.lineWidth = 1.0
        rootContainer.layer?.addSublayer(innerBorderLayer)

        activePageContainer.wantsLayer = true
        activePageContainer.layer?.masksToBounds = false
        rootContainer.addSubview(activePageContainer)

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

        // Hover tooltip pill
        tooltipView.isHidden = true
        tooltipView.alphaValue = 0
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

        backdropView.isHidden = reduceTransparency
        solidBackdropView.isHidden = !reduceTransparency

        if reduceTransparency {
            solidBackdropView.layer?.backgroundColor = (effectiveDark
                ? NSColor(white: 0.14, alpha: 1.0)
                : NSColor(white: 0.96, alpha: 1.0)).cgColor
            backdropView.alphaValue = 1.0
        } else {
            backdropView.material = effectiveDark ? .hudWindow : .popover
            backdropView.alphaValue = CGFloat(appearance.opacity)
        }

        ringGuidesLayer.strokeColor = (effectiveDark
            ? NSColor.white.withAlphaComponent(0.10)
            : NSColor.black.withAlphaComponent(0.08)).cgColor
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
    }

    public func render(
        layout: PageLayoutResult,
        page: OrbitalPage,
        appearance: AppearanceConfiguration,
        showTooltips: Bool,
        isAtRoot: Bool,
        iconCache: IconCache,
        applicationService: ApplicationService
    ) {
        self.currentLayout = layout
        self.showTooltips = showTooltips
        self.isAtRoot = isAtRoot
        self.currentFolderTitle = isAtRoot ? nil : page.name

        clearOutgoingContainers()
        applyThemeAndAccessibility(appearance: appearance)
        layoutBackdrop(for: layout)

        let newContainer = buildPageContainer(
            layout: layout,
            page: page,
            appearance: appearance,
            iconCache: iconCache,
            applicationService: applicationService
        )
        activePageContainer.removeFromSuperview()
        activePageContainer = newContainer
        rootContainer.addSubview(activePageContainer, positioned: .below, relativeTo: emptyStateStack)

        updateOverlays(layout: layout, page: page, isAtRoot: isAtRoot)
        hideTooltip(animated: false)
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
        switch motion {
        case .disabled:
            rootLayer.opacity = 1.0
            rootLayer.transform = CATransform3DIdentity
        case .reduced:
            rootLayer.opacity = 0.0
            rootLayer.transform = CATransform3DIdentity
        case .full:
            rootLayer.opacity = 0.0
            rootLayer.transform = Self.centeredScaleTransform(scale: 0.85, size: rootContainer.bounds.size)
        }
        CATransaction.commit()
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
        let size = rootContainer.bounds.size

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        rootLayer.removeAllAnimations()
        removeItemEntranceAnimations(in: activePageContainer)
        CATransaction.commit()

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
            let fromTransform = (startOpacity > 0.05 && startScale > 0.1)
                ? startTransform
                : Self.centeredScaleTransform(scale: 0.85, size: size)
            let timing = CAMediaTimingFunction(controlPoints: 0.16, 1.0, 0.3, 1.0)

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

            CATransaction.commit()
        }
    }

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
        let size = rootContainer.bounds.size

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
            let targetTransform = Self.centeredScaleTransform(scale: 0.88, size: size)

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
        duration: CFTimeInterval = 0.21,
        completion: @escaping @MainActor () -> Void
    ) {
        self.currentLayout = layout
        self.showTooltips = showTooltips
        self.isAtRoot = isAtRoot
        self.currentFolderTitle = isAtRoot ? nil : page.name

        hideTooltip(animated: false)
        applyThemeAndAccessibility(appearance: appearance)
        layoutBackdrop(for: layout)

        let outgoing = activePageContainer
        outgoing.isInteractive = false
        outgoingPageContainers.append(outgoing)

        let incoming = buildPageContainer(
            layout: layout,
            page: page,
            appearance: appearance,
            iconCache: iconCache,
            applicationService: applicationService
        )
        activePageContainer = incoming
        rootContainer.addSubview(incoming, positioned: .above, relativeTo: outgoing)

        updateOverlays(layout: layout, page: page, isAtRoot: isAtRoot)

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

        // Allow clicking the warning banner if shown
        if !warningBanner.isHidden {
            let bannerPt = warningBanner.convert(local, from: self)
            if warningBanner.bounds.contains(bannerPt) {
                return warningBanner.hitTest(local)
            }
        }

        // Check circular donut silhouette: transparent outer corners AND the open center hole at Root dismiss on click.
        let dist = hypot(local.x - layout.center.x, local.y - layout.center.y)
        if dist > layout.outerDiscRadius {
            return self
        }
        if isAtRoot && dist < innerHoleRadius(for: layout) {
            return self
        }

        return super.hitTest(point)
    }

    public override func mouseDown(with event: NSEvent) {
        guard let layout = currentLayout else { return }
        let local = convert(event.locationInWindow, from: nil)
        let dist = hypot(local.x - layout.center.x, local.y - layout.center.y)
        if dist > layout.outerDiscRadius || (isAtRoot && dist < innerHoleRadius(for: layout)) {
            onClickOutsideDisc?()
        }
    }

    public override func rightMouseDown(with event: NSEvent) {
        onClickOutsideDisc?()
    }

    // MARK: - Private Builders

    private func layoutBackdrop(for layout: PageLayoutResult) {
        let size = layout.panelSize
        let fullRect = CGRect(origin: .zero, size: size)

        CATransaction.begin()
        CATransaction.setDisableActions(true)

        rootContainer.layer?.transform = CATransform3DIdentity
        rootContainer.frame = fullRect

        let discRect = CGRect(
            x: layout.center.x - layout.outerDiscRadius,
            y: layout.center.y - layout.outerDiscRadius,
            width: layout.outerDiscRadius * 2,
            height: layout.outerDiscRadius * 2
        )
        let holeRadius = innerHoleRadius(for: layout)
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
        backdropView.maskImage = Self.makeDonutMaskImage(outerDiameter: discRect.width, holeRadius: holeRadius)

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

        // Concentric ring guides
        let guidesPath = CGMutablePath()
        for ring in layout.rings {
            let r = ring.radius
            guidesPath.addEllipse(in: CGRect(
                x: layout.center.x - r,
                y: layout.center.y - r,
                width: r * 2,
                height: r * 2
            ))
        }
        ringGuidesLayer.frame = fullRect
        ringGuidesLayer.path = guidesPath

        outerBorderLayer.frame = fullRect
        outerBorderLayer.path = CGPath(ellipseIn: discRect.insetBy(dx: 0.5, dy: 0.5), transform: nil)

        let holeRect = CGRect(
            x: layout.center.x - holeRadius,
            y: layout.center.y - holeRadius,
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
        applicationService: ApplicationService
    ) -> FlippedView {
        let container = FlippedView(frame: CGRect(origin: .zero, size: layout.panelSize))
        container.wantsLayer = true
        container.layer?.masksToBounds = false

        let effectiveDark = isEffectiveDarkAppearance()
        let motion = AccessibilitySupport.effectiveMotionStyle(for: appearance)
        let runningSnapshot = applicationService.runningApplicationsSnapshot()

        for ring in layout.rings {
            for itemLayout in ring.items {
                let iconImage = iconCache.icon(for: itemLayout.item)
                let isMissing: Bool
                let isRunning: Bool
                if case .application(let ref) = itemLayout.item.kind {
                    let resolution = applicationService.resolve(ref)
                    isMissing = !resolution.isAvailable
                    isRunning = !isMissing && runningSnapshot.isRunning(ref, resolvedURL: resolution.resolvedURL)
                } else {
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
                    isDark: effectiveDark
                )
                itemView.onHoverChanged = { [weak self] hovered in
                    guard let self else { return }
                    if hovered {
                        self.showTooltip(for: itemLayout, isMissing: isMissing)
                    } else {
                        self.hideTooltip(animated: true)
                    }
                }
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
        if isAtRoot {
            // Keep the center completely open as a transparent hole at Root (clicking outside or in the hole dismisses).
            centerButton.isHidden = true
        } else {
            centerButton.isHidden = false
            centerButton.frame = layout.centerControlFrame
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
            let yPos = layout.centerControlFrame.minY - stackH - 12
            emptyStateStack.frame = CGRect(
                x: layout.center.x - stackW * 0.5,
                y: max(18, yPos),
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
                x: layout.center.x - bannerSize.width * 0.5,
                y: max(12, layout.panelSize.height - bannerSize.height - 14),
                width: bannerSize.width,
                height: bannerSize.height
            )
            warningBanner.isHidden = false
        } else {
            warningBanner.isHidden = true
        }
    }

    @objc private func handleEditButtonClick() {
        onRequestEditSettings?()
    }

    private func showTooltip(for itemLayout: ItemLayout, isMissing: Bool) {
        guard showTooltips, let layout = currentLayout else { return }
        let suffix: String
        if isMissing {
            suffix = " (Missing)"
        } else if case .folder(let page) = itemLayout.item.kind {
            let count = page.directItemCount
            suffix = count == 1 ? " · 1 item" : " · \(count) items"
        } else {
            suffix = ""
        }
        tooltipView.text = itemLayout.item.displayName + suffix
        let pillSize = tooltipView.fittingPillSize(maxWidth: max(140, layout.panelSize.width - 28))

        // Position neatly above the hovered item (or below if near the top edge of the panel)
        var x = itemLayout.center.x - pillSize.width * 0.5
        x = min(max(8, x), layout.panelSize.width - pillSize.width - 8)
        let preferredY = itemLayout.hitFrame.minY - pillSize.height - 8
        let y: CGFloat
        if preferredY >= 6 {
            y = preferredY
        } else {
            y = min(layout.panelSize.height - pillSize.height - 6, itemLayout.hitFrame.maxY + 8)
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
            subview.layer?.removeAnimation(forKey: "orbital.open.radiate")
        }
    }

    /// Pure centered scale transform keeping AppKit's native (0, 0) layer anchorPoint untouched
    /// so NSView layout never fights layer.position or causes drift/jumping.
    static func centeredScaleTransform(scale: CGFloat, size: CGSize) -> CATransform3D {
        if abs(scale - 1.0) < 0.0001 { return CATransform3DIdentity }
        let cx = size.width * 0.5
        let cy = size.height * 0.5
        var t = CATransform3DIdentity
        t = CATransform3DTranslate(t, cx, cy, 0)
        t = CATransform3DScale(t, scale, scale, 1.0)
        t = CATransform3DTranslate(t, -cx, -cy, 0)
        return t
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
    private static func makeDonutMaskImage(outerDiameter: CGFloat, holeRadius: CGFloat) -> NSImage {
        let side = max(4, ceil(outerDiameter))
        let image = NSImage(size: NSSize(width: side, height: side), flipped: false) { rect in
            let path = NSBezierPath(ovalIn: rect)
            let holeDiameter = min(side - 4, max(0, holeRadius * 2))
            if holeDiameter > 2 {
                let holeRect = NSRect(
                    x: (rect.width - holeDiameter) * 0.5,
                    y: (rect.height - holeDiameter) * 0.5,
                    width: holeDiameter,
                    height: holeDiameter
                )
                path.appendOval(in: holeRect)
            }
            path.windingRule = .evenOdd
            NSColor.black.setFill()
            path.fill()
            return true
        }
        image.capInsets = NSEdgeInsets()
        image.resizingMode = .stretch
        return image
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
    var onHoverChanged: ((Bool) -> Void)?
    var onActivate: ((OrbitalItem) -> Void)?

    private let itemLayout: ItemLayout
    private let hoverScale: CGFloat
    private let motionStyle: MotionStyle
    private let isDark: Bool
    private let isMissing: Bool
    private let isRunning: Bool

    private let highlightLayer = CALayer()
    private let runningDotLayer = CALayer()
    private let iconImageView = NSImageView()
    private var trackingArea: NSTrackingArea?
    private var isHovered = false
    private var isPressed = false

    var itemCenter: CGPoint { itemLayout.center }

    override var isFlipped: Bool { true }

    init(
        itemLayout: ItemLayout,
        icon: NSImage,
        isMissing: Bool,
        isRunning: Bool,
        hoverScale: CGFloat,
        motionStyle: MotionStyle,
        isDark: Bool
    ) {
        self.itemLayout = itemLayout
        self.hoverScale = hoverScale
        self.motionStyle = motionStyle
        self.isDark = isDark
        self.isMissing = isMissing
        self.isRunning = isRunning
        super.init(frame: itemLayout.hitFrame)

        wantsLayer = true
        layer?.masksToBounds = false

        highlightLayer.frame = bounds
        highlightLayer.cornerRadius = bounds.width * 0.5
        highlightLayer.backgroundColor = (isDark
            ? NSColor.white.withAlphaComponent(0.18)
            : NSColor.black.withAlphaComponent(0.10)).cgColor
        highlightLayer.borderColor = (isDark
            ? NSColor.white.withAlphaComponent(0.30)
            : NSColor.black.withAlphaComponent(0.16)).cgColor
        highlightLayer.borderWidth = 1.0
        highlightLayer.opacity = 0.0
        layer?.addSublayer(highlightLayer)

        let iconSize = itemLayout.iconFrame.size
        iconImageView.frame = CGRect(
            x: (bounds.width - iconSize.width) * 0.5,
            y: (bounds.height - iconSize.height) * 0.5,
            width: iconSize.width,
            height: iconSize.height
        )
        iconImageView.image = icon
        iconImageView.imageScaling = .scaleProportionallyUpOrDown
        iconImageView.wantsLayer = true
        if isMissing {
            iconImageView.alphaValue = 0.72
        }
        addSubview(iconImageView)

        if isRunning {
            let dotSize = max(4.0, min(5.5, iconSize.height * 0.095))
            runningDotLayer.frame = CGRect(
                x: (bounds.width - dotSize) * 0.5,
                y: iconImageView.frame.maxY + 2.0,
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
        setAccessibilityHelp(itemLayout.item.isFolder ? "Opens virtual folder" : "Launches application")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingArea {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        let r = bounds.width * 0.5
        let dist = hypot(local.x - r, local.y - r)
        return dist <= r ? self : nil
    }

    override func mouseEntered(with event: NSEvent) {
        guard !isHovered else { return }
        isHovered = true
        updateScaleAndHighlight()
        onHoverChanged?(true)
    }

    override func mouseExited(with event: NSEvent) {
        let wasActive = isHovered || isPressed
        isHovered = false
        isPressed = false
        if wasActive {
            updateScaleAndHighlight()
            onHoverChanged?(false)
        }
    }

    override func mouseDown(with event: NSEvent) {
        isPressed = true
        updateScaleAndHighlight()
    }

    override func mouseUp(with event: NSEvent) {
        let local = convert(event.locationInWindow, from: nil)
        let r = bounds.width * 0.5
        let inside = hypot(local.x - r, local.y - r) <= r
        let wasPressed = isPressed
        isPressed = false
        updateScaleAndHighlight()
        if wasPressed && inside {
            onActivate?(itemLayout.item)
        }
    }

    override func accessibilityPerformPress() -> Bool {
        onActivate?(itemLayout.item)
        return true
    }

    private func updateScaleAndHighlight() {
        guard let layer else { return }

        let targetScale: CGFloat
        let targetHighlight: Float
        let duration: CFTimeInterval

        if isPressed {
            targetScale = motionStyle == .full ? 0.94 : 1.0
            targetHighlight = 1.0
            duration = 0.08
        } else if isHovered {
            targetScale = motionStyle == .full ? hoverScale : 1.0
            targetHighlight = 0.92
            duration = 0.10
        } else {
            targetScale = 1.0
            targetHighlight = 0.0
            duration = 0.11
        }

        let targetTransform = LauncherRadialView.centeredScaleTransform(scale: targetScale, size: bounds.size)

        if motionStyle == .disabled {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            layer.transform = targetTransform
            highlightLayer.opacity = targetHighlight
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

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.transform = targetTransform
        layer.add(scaleAnim, forKey: "orbital.item.scale")
        highlightLayer.opacity = targetHighlight
        highlightLayer.add(hiAnim, forKey: "orbital.item.highlight")
        CATransaction.commit()
    }

    private func accessibilityDescriptionString() -> String {
        switch itemLayout.item.kind {
        case .application(let app):
            if isMissing { return "\(app.name), missing application" }
            return isRunning ? "\(app.name), running" : app.name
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
    private var isHovered = false
    private var isPressed = false
    private var isDark = true
    private var reduceTransparency = false
    private var backdropOpacity: CGFloat = 0.92
    private var motionStyle: MotionStyle = .full

    override var isFlipped: Bool { true }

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
        buttonBackdropView.maskImage = Self.makeCircleMask(diameter: bounds.width)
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

    private static func makeCircleMask(diameter: CGFloat) -> NSImage {
        let side = max(2, ceil(diameter))
        let image = NSImage(size: NSSize(width: side, height: side), flipped: false) { rect in
            NSColor.black.setFill()
            NSBezierPath(ovalIn: rect).fill()
            return true
        }
        image.capInsets = NSEdgeInsets()
        image.resizingMode = .stretch
        return image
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
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func applyStyle(isDark: Bool, prominent: Bool) {
        let bg: NSColor
        let fg: NSColor
        if prominent {
            bg = isDark ? NSColor(white: 0.08, alpha: 0.88) : NSColor(white: 0.14, alpha: 0.88)
            fg = .white
        } else {
            bg = isDark ? NSColor.black.withAlphaComponent(0.36) : NSColor.white.withAlphaComponent(0.75)
            fg = isDark ? NSColor.white.withAlphaComponent(0.92) : NSColor.labelColor
        }
        layer?.backgroundColor = bg.cgColor
        layer?.borderColor = (isDark ? NSColor.white.withAlphaComponent(0.18) : NSColor.black.withAlphaComponent(0.10)).cgColor
        layer?.borderWidth = 0.75
        textField.textColor = fg
    }

    func fittingPillSize(maxWidth: CGFloat) -> CGSize {
        textField.sizeToFit()
        let w = min(maxWidth, ceil(textField.frame.width) + 18)
        let h = ceil(textField.frame.height) + 8
        return CGSize(width: w, height: h)
    }

    override func layout() {
        super.layout()
        layer?.cornerRadius = bounds.height * 0.5
        textField.frame = CGRect(x: 9, y: (bounds.height - textField.fittingSize.height) * 0.5, width: max(0, bounds.width - 18), height: textField.fittingSize.height)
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
