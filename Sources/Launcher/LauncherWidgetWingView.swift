import AppKit
import QuartzCore

/// Actions emitted when the user clicks an item or control inside the side widget panel.
public enum WidgetAction: Equatable, Sendable {
    public enum SystemSettingsPane: String, Equatable, Sendable {
        case battery
        case storage
        case network
        case displays
        case bluetooth
        case sound
        case about

        public var urlString: String {
            switch self {
            case .battery:
                return "x-apple.systempreferences:com.apple.Battery-Settings.extension"
            case .storage:
                return "x-apple.systempreferences:com.apple.settings.Storage"
            case .network:
                return "x-apple.systempreferences:com.apple.Network-Settings.extension"
            case .displays:
                return "x-apple.systempreferences:com.apple.Displays-Settings.extension"
            case .bluetooth:
                return "x-apple.systempreferences:com.apple.BluetoothSettings"
            case .sound:
                return "x-apple.systempreferences:com.apple.Sound-Settings.extension"
            case .about:
                return "x-apple.systempreferences:com.apple.SystemProfiler.AboutExtension"
            }
        }
    }

    case openSystemSettings(SystemSettingsPane)
    case openActivityMonitor
    case openCalendar
    case openOrbitalWidgetsSettings
    case toggleAudioMute
    case setAudioVolume(Float)
}

/// Hosts the stack of interactive macOS telemetry widgets inside the side wing of `LauncherRadialView`.
@MainActor
public final class LauncherWidgetWingView: NSView {
    public var onWidgetAction: ((WidgetAction) -> Void)?

    private var rowViews: [UUID: WidgetRowBaseView] = [:]
    private var orderedRowViews: [WidgetRowBaseView] = []
    private var lastSnapshot: SystemTelemetrySnapshot = .placeholder
    private var isDark: Bool = true
    private var accent: NSColor = .controlAccentColor
    private var motionStyle: MotionStyle = .full

    public override var isFlipped: Bool { true }

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.masksToBounds = false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// The wing spans the whole composed launcher (ring included) so rows can be positioned in shared coordinates.
    /// Only the widget rows themselves take clicks; everything else falls through to the ring items beneath
    /// (otherwise the wing would swallow direct clicks on app icons) or to the radial view's own handling.
    public override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        return hit === self ? nil : hit
    }

    /// Clears hover / pressed / scrubbing state so a re-opened launcher never shows a stale highlight.
    public func resetInteractionState() {
        for rowView in orderedRowViews {
            rowView.resetInteractionState()
        }
    }

    /// Rebuilds or updates widget rows to match `wingLayout`, theme, accent, and latest telemetry snapshot.
    public func configure(
        wingLayout: WidgetWingLayout,
        isDark: Bool,
        accent: NSColor,
        motionStyle: MotionStyle,
        snapshot: SystemTelemetrySnapshot
    ) {
        self.isDark = isDark
        self.accent = accent
        self.motionStyle = motionStyle
        self.lastSnapshot = snapshot

        let newIDs = wingLayout.rows.map(\.id)
        let existingIDs = orderedRowViews.map(\.widgetID)

        if newIDs != existingIDs {
            orderedRowViews.forEach { $0.removeFromSuperview() }
            orderedRowViews.removeAll()
            rowViews.removeAll()

            for row in wingLayout.rows {
                let rowView = makeRowView(for: row)
                rowView.onAction = { [weak self] action in
                    self?.onWidgetAction?(action)
                }
                addSubview(rowView)
                rowViews[row.id] = rowView
                orderedRowViews.append(rowView)
            }
        }

        for row in wingLayout.rows {
            guard let rowView = rowViews[row.id] else { continue }
            rowView.frame = row.frame
            rowView.applyStyle(isDark: isDark, accent: accent, motionStyle: motionStyle)
            rowView.update(with: snapshot)
        }
    }

    /// Updates live telemetry numbers & meters in place without rebuilding any subviews.
    public func updateTelemetry(_ snapshot: SystemTelemetrySnapshot) {
        self.lastSnapshot = snapshot
        for rowView in orderedRowViews {
            rowView.update(with: snapshot)
        }
    }

    /// Subtle staggered entrance synchronized with the main ring's Bloom opening animation.
    public func addBloomEntranceAnimations(side: WidgetHorizontalSide) {
        guard !orderedRowViews.isEmpty else { return }
        let now = CACurrentMediaTime()
        let xOffset: CGFloat = (side == .right) ? -14 : 14

        for (idx, rowView) in orderedRowViews.enumerated() {
            guard let rowLayer = rowView.layer else { continue }
            let delay = min(0.16, 0.04 + Double(idx) * 0.025)
            let beginTime = rowLayer.convertTime(now, from: nil) + delay

            let slide = CASpringAnimation(keyPath: "transform")
            slide.fromValue = NSValue(caTransform3D: CATransform3DMakeTranslation(xOffset, 0, 0))
            slide.toValue = NSValue(caTransform3D: CATransform3DIdentity)
            slide.mass = 1.0
            slide.stiffness = 300
            slide.damping = 26
            slide.duration = min(0.45, slide.settlingDuration)
            slide.beginTime = beginTime
            slide.fillMode = .backwards

            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = Float(0.0)
            fade.toValue = Float(1.0)
            fade.duration = 0.16
            fade.beginTime = beginTime
            fade.fillMode = .backwards
            fade.timingFunction = CAMediaTimingFunction(name: .easeOut)

            rowLayer.add(slide, forKey: Self.bloomTransformKey)
            rowLayer.add(fade, forKey: Self.bloomOpacityKey)
        }
    }

    public func removeEntranceAnimations() {
        for rowView in orderedRowViews {
            rowView.layer?.removeAnimation(forKey: Self.bloomTransformKey)
            rowView.layer?.removeAnimation(forKey: Self.bloomOpacityKey)
        }
    }

    var rowCountForTesting: Int { orderedRowViews.count }
    func rowViewForTesting(at index: Int) -> NSView? {
        orderedRowViews.indices.contains(index) ? orderedRowViews[index] : nil
    }

    private static let bloomTransformKey = "orbital.widget.bloom.slide"
    private static let bloomOpacityKey = "orbital.widget.bloom.fade"

    private func makeRowView(for row: WidgetRowLayout) -> WidgetRowBaseView {
        switch row.item.kind {
        case .battery:
            return BatteryWidgetRowView(widgetID: row.id, frame: row.frame)
        case .system:
            return SystemMetricRowView(widgetID: row.id, mode: .combinedSystem, frame: row.frame)
        case .cpu:
            return SystemMetricRowView(widgetID: row.id, mode: .cpuOnly, frame: row.frame)
        case .storage:
            return BarMetricRowView(widgetID: row.id, mode: .storage, frame: row.frame)
        case .memory:
            return BarMetricRowView(widgetID: row.id, mode: .memory, frame: row.frame)
        case .network:
            return NetworkWidgetRowView(widgetID: row.id, frame: row.frame)
        case .audio:
            return AudioWidgetRowView(widgetID: row.id, frame: row.frame)
        case .clock:
            return ClockWidgetRowView(widgetID: row.id, frame: row.frame)
        case .uptime:
            return UptimeWidgetRowView(widgetID: row.id, frame: row.frame)
        case .quickControls:
            return QuickControlsRowView(widgetID: row.id, frame: row.frame)
        }
    }
}

// MARK: - Shared Base Row

@MainActor
private class WidgetRowBaseView: NSView {
    let widgetID: UUID
    var onAction: ((WidgetAction) -> Void)?

    var isDark: Bool = true
    var accent: NSColor = .controlAccentColor
    var motionStyle: MotionStyle = .full
    var clickAction: WidgetAction?

    private let hoverLayer = CALayer()
    private var trackingArea: NSTrackingArea?
    private var isHovered = false
    private var isPressed = false

    /// Clicks act even when the launcher panel is not the key window (see `LauncherRadialView.acceptsFirstMouse`).
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override var isFlipped: Bool { true }

    init(widgetID: UUID, frame: CGRect) {
        self.widgetID = widgetID
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = false

        hoverLayer.cornerRadius = 10
        hoverLayer.opacity = 0
        layer?.addSublayer(hoverLayer)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    var primaryTextColor: NSColor {
        isDark ? NSColor.white.withAlphaComponent(0.95) : NSColor(white: 0.10, alpha: 0.94)
    }

    var secondaryTextColor: NSColor {
        isDark ? NSColor.white.withAlphaComponent(0.66) : NSColor(white: 0.34, alpha: 0.90)
    }

    var trackColor: NSColor {
        isDark ? NSColor.white.withAlphaComponent(0.14) : NSColor.black.withAlphaComponent(0.11)
    }

    var iconTintColor: NSColor {
        isDark ? NSColor.white.withAlphaComponent(0.88) : NSColor(white: 0.16, alpha: 0.86)
    }

    func applyStyle(isDark: Bool, accent: NSColor, motionStyle: MotionStyle) {
        self.isDark = isDark
        self.accent = accent
        self.motionStyle = motionStyle
        refreshHoverLayerAppearance()
    }

    func update(with snapshot: SystemTelemetrySnapshot) {}

    func resetInteractionState() {
        guard isHovered || isPressed else { return }
        isHovered = false
        isPressed = false
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        hoverLayer.opacity = 0
        CATransaction.commit()
    }

    override func accessibilityPerformPress() -> Bool {
        guard let clickAction else { return false }
        onAction?(clickAction)
        return true
    }

    /// Live telemetry ticks repeat mostly identical values; skip redundant text/image/colour writes so
    /// nothing is re-laid-out or redrawn unless it actually changed.
    func setText(_ label: NSTextField, _ text: String) {
        if label.stringValue != text {
            label.stringValue = text
        }
    }

    func setSymbol(_ imageView: NSImageView, _ name: String, pointSize: CGFloat, weight: NSFont.Weight, accessibilityDescription: String? = nil) {
        let image = WidgetSymbolCache.image(name, pointSize: pointSize, weight: weight, accessibilityDescription: accessibilityDescription)
        if imageView.image !== image {
            imageView.image = image
        }
    }

    func setTint(_ imageView: NSImageView, _ color: NSColor) {
        if imageView.contentTintColor != color {
            imageView.contentTintColor = color
        }
    }

    func setAccessibilityLabelIfChanged(_ text: String) {
        if accessibilityLabel() != text {
            setAccessibilityLabel(text)
        }
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        hoverLayer.frame = bounds.insetBy(dx: -6, dy: -2)
        CATransaction.commit()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingArea {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: bounds.insetBy(dx: -6, dy: -2),
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        guard clickAction != nil else { return }
        isHovered = true
        refreshHoverLayerAppearance()
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        isPressed = false
        refreshHoverLayerAppearance()
    }

    override func mouseDown(with event: NSEvent) {
        guard clickAction != nil else { return }
        isPressed = true
        refreshHoverLayerAppearance()
    }

    override func mouseUp(with event: NSEvent) {
        let wasPressed = isPressed
        isPressed = false
        refreshHoverLayerAppearance()
        guard wasPressed, let clickAction else { return }
        let local = convert(event.locationInWindow, from: nil)
        if bounds.insetBy(dx: -6, dy: -2).contains(local) {
            onAction?(clickAction)
        }
    }

    private func refreshHoverLayerAppearance() {
        guard clickAction != nil else {
            hoverLayer.opacity = 0
            return
        }
        let bg: NSColor
        if isPressed {
            bg = isDark ? NSColor.white.withAlphaComponent(0.14) : NSColor.black.withAlphaComponent(0.10)
        } else {
            bg = isDark ? NSColor.white.withAlphaComponent(0.08) : NSColor.black.withAlphaComponent(0.05)
        }
        hoverLayer.backgroundColor = bg.cgColor
        let targetOpacity: Float = (isHovered || isPressed) ? 1.0 : 0.0
        if motionStyle == .disabled {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            hoverLayer.opacity = targetOpacity
            CATransaction.commit()
        } else {
            hoverLayer.opacity = targetOpacity
        }
    }

    func makeTitleLabel(_ text: String) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.font = NSFont.systemFont(ofSize: 13, weight: .semibold)
        label.lineBreakMode = .byTruncatingTail
        label.maximumNumberOfLines = 1
        return label
    }

    func makeSubtitleLabel(_ text: String = "") -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.font = NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .regular)
        label.lineBreakMode = .byTruncatingTail
        label.maximumNumberOfLines = 1
        return label
    }
}

// MARK: - Battery Widget

@MainActor
private final class BatteryWidgetRowView: WidgetRowBaseView {
    private let batteryGlyph = BatteryGlyphView()
    private let plugSymbolView = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "Battery")
    private let subtitleLabel = NSTextField(labelWithString: "")
    private let trailingSymbolView = NSImageView()

    override init(widgetID: UUID, frame: CGRect) {
        super.init(widgetID: widgetID, frame: frame)
        clickAction = .openSystemSettings(.battery)
        toolTip = "Open Battery Settings"

        addSubview(batteryGlyph)

        plugSymbolView.imageScaling = .scaleProportionallyDown
        plugSymbolView.isHidden = true
        addSubview(plugSymbolView)

        titleLabel.font = NSFont.systemFont(ofSize: 13, weight: .semibold)
        titleLabel.lineBreakMode = .byTruncatingTail
        addSubview(titleLabel)

        subtitleLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .regular)
        subtitleLabel.lineBreakMode = .byTruncatingTail
        addSubview(subtitleLabel)

        trailingSymbolView.imageScaling = .scaleProportionallyDown
        trailingSymbolView.wantsLayer = true
        addSubview(trailingSymbolView)

        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityHelp("Opens Battery Settings")
    }

    override func applyStyle(isDark: Bool, accent: NSColor, motionStyle: MotionStyle) {
        super.applyStyle(isDark: isDark, accent: accent, motionStyle: motionStyle)
        titleLabel.textColor = primaryTextColor
        subtitleLabel.textColor = secondaryTextColor
        batteryGlyph.borderColor = isDark ? NSColor.white.withAlphaComponent(0.88) : NSColor(white: 0.18, alpha: 0.84)
        setSymbol(plugSymbolView, "powerplug.fill", pointSize: 18, weight: .medium)
        setTint(plugSymbolView, iconTintColor)
    }

    private static let chargeGreen = NSColor(red: 0.24, green: 0.86, blue: 0.48, alpha: 1.0)
    private static let boltGreen = NSColor(red: 0.24, green: 0.90, blue: 0.52, alpha: 1.0)

    override func update(with snapshot: SystemTelemetrySnapshot) {
        let bat = snapshot.battery
        setText(subtitleLabel, WidgetTelemetryFormatter.batterySubtitle(for: bat))
        let trailingWasHidden = trailingSymbolView.isHidden

        if bat.hasBattery {
            batteryGlyph.isHidden = false
            plugSymbolView.isHidden = true
            let pct = bat.percentage ?? 0
            batteryGlyph.level = CGFloat(pct) / 100.0
            if bat.isLowPowerMode && !bat.isCharging {
                batteryGlyph.fillColor = .systemYellow
            } else if bat.isCharging || pct >= 25 {
                batteryGlyph.fillColor = Self.chargeGreen
            } else if pct >= 12 {
                batteryGlyph.fillColor = .systemOrange
            } else {
                batteryGlyph.fillColor = .systemRed
            }

            if bat.isCharging {
                trailingSymbolView.isHidden = false
                setSymbol(trailingSymbolView, "bolt.fill", pointSize: 15, weight: .semibold, accessibilityDescription: "Charging")
                setTint(trailingSymbolView, Self.boltGreen)
                trailingSymbolView.layer?.shadowColor = Self.boltGreen.cgColor
                trailingSymbolView.layer?.shadowRadius = 6
                trailingSymbolView.layer?.shadowOpacity = isDark ? 0.65 : 0.2
                trailingSymbolView.layer?.shadowOffset = .zero
            } else if bat.isLowPowerMode {
                trailingSymbolView.isHidden = false
                setSymbol(trailingSymbolView, "leaf.fill", pointSize: 15, weight: .semibold, accessibilityDescription: "Low Power Mode")
                setTint(trailingSymbolView, .systemYellow)
                trailingSymbolView.layer?.shadowOpacity = 0
            } else if bat.isOnACPower {
                trailingSymbolView.isHidden = false
                setSymbol(trailingSymbolView, "powerplug.fill", pointSize: 13, weight: .medium, accessibilityDescription: "Plugged in")
                setTint(trailingSymbolView, secondaryTextColor)
                trailingSymbolView.layer?.shadowOpacity = 0
            } else {
                trailingSymbolView.isHidden = true
            }
        } else {
            batteryGlyph.isHidden = true
            plugSymbolView.isHidden = false
            trailingSymbolView.isHidden = true
        }

        setAccessibilityLabelIfChanged("Battery, \(subtitleLabel.stringValue)")
        if trailingSymbolView.isHidden != trailingWasHidden {
            needsLayout = true
        }
    }

    override func layout() {
        super.layout()
        let midY = bounds.height * 0.5
        batteryGlyph.frame = CGRect(x: 0, y: (midY - 8).rounded(), width: 29, height: 16)
        plugSymbolView.frame = CGRect(x: 3, y: (midY - 11).rounded(), width: 22, height: 22)

        let trailingW: CGFloat = trailingSymbolView.isHidden ? 0 : 24
        if !trailingSymbolView.isHidden {
            trailingSymbolView.frame = CGRect(x: bounds.width - trailingW, y: (midY - 10).rounded(), width: trailingW, height: 20)
        }

        let textX: CGFloat = 38
        let textW = max(40, bounds.width - textX - trailingW - 6)
        titleLabel.frame = CGRect(x: textX, y: 4, width: textW, height: 17)
        subtitleLabel.frame = CGRect(x: textX, y: 22, width: textW, height: 16)
    }
}

@MainActor
private final class BatteryGlyphView: NSView {
    var level: CGFloat = 0.8 { didSet { if level != oldValue { needsDisplay = true } } }
    var fillColor: NSColor = .systemGreen { didSet { if fillColor != oldValue { needsDisplay = true } } }
    var borderColor: NSColor = .white { didSet { if borderColor != oldValue { needsDisplay = true } } }

    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.setAllowsAntialiasing(true)
        ctx.setShouldAntialias(true)

        let bodyRect = CGRect(x: 1, y: 1.5, width: bounds.width - 5.5, height: bounds.height - 3)
        let bodyPath = CGPath(roundedRect: bodyRect, cornerWidth: 3.5, cornerHeight: 3.5, transform: nil)
        ctx.setStrokeColor(borderColor.cgColor)
        ctx.setLineWidth(1.5)
        ctx.addPath(bodyPath)
        ctx.strokePath()

        // Right terminal cap
        let capRect = CGRect(x: bodyRect.maxX + 1.5, y: bounds.midY - 3, width: 2.2, height: 6)
        let capPath = CGPath(roundedRect: capRect, cornerWidth: 1.1, cornerHeight: 1.1, transform: nil)
        ctx.setFillColor(borderColor.cgColor)
        ctx.addPath(capPath)
        ctx.fillPath()

        // Inner charge fill
        let clamped = min(1.0, max(0.06, level))
        let maxFillW = bodyRect.width - 4.5
        let fillRect = CGRect(
            x: bodyRect.minX + 2.25,
            y: bodyRect.minY + 2.25,
            width: max(2.5, maxFillW * clamped),
            height: bodyRect.height - 4.5
        )
        let fillPath = CGPath(roundedRect: fillRect, cornerWidth: 1.8, cornerHeight: 1.8, transform: nil)
        ctx.setFillColor(fillColor.cgColor)
        ctx.addPath(fillPath)
        ctx.fillPath()
    }
}

// MARK: - System (CPU & RAM) & CPU-Only Widgets with 5-Bar Equalizer

@MainActor
private final class SystemMetricRowView: WidgetRowBaseView {
    enum Mode {
        case combinedSystem
        case cpuOnly
    }

    private let mode: Mode
    private let iconView = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let subtitleLabel = NSTextField(labelWithString: "")
    private let barMeter = SignalBarsView(barCount: 5)

    init(widgetID: UUID, mode: Mode, frame: CGRect) {
        self.mode = mode
        super.init(widgetID: widgetID, frame: frame)
        clickAction = .openActivityMonitor
        toolTip = "Open Activity Monitor"

        iconView.imageScaling = .scaleProportionallyDown
        addSubview(iconView)

        titleLabel.stringValue = (mode == .combinedSystem) ? "System" : "CPU"
        titleLabel.font = NSFont.systemFont(ofSize: 13, weight: .semibold)
        titleLabel.lineBreakMode = .byTruncatingTail
        addSubview(titleLabel)

        subtitleLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .regular)
        subtitleLabel.lineBreakMode = .byTruncatingTail
        addSubview(subtitleLabel)

        addSubview(barMeter)

        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityHelp("Opens Activity Monitor")
    }

    override func applyStyle(isDark: Bool, accent: NSColor, motionStyle: MotionStyle) {
        super.applyStyle(isDark: isDark, accent: accent, motionStyle: motionStyle)
        let symName = (mode == .combinedSystem) ? "cpu" : "gauge.with.dots.needle.67percent"
        setSymbol(iconView, symName, pointSize: 19, weight: .regular)
        setTint(iconView, iconTintColor)
        titleLabel.textColor = primaryTextColor
        subtitleLabel.textColor = secondaryTextColor
        barMeter.inactiveColor = trackColor
        barMeter.activeColor = accent
    }

    override func update(with snapshot: SystemTelemetrySnapshot) {
        let cpuText: String
        let cpuFraction: Double
        if let usage = snapshot.cpu.usagePercent {
            cpuText = "\(Int(usage.rounded()))%"
            cpuFraction = usage / 100.0
        } else {
            let estimated = min(100, max(0, (snapshot.cpu.loadAverage1m / Double(max(1, snapshot.cpu.activeCores))) * 100.0))
            cpuText = "\(Int(estimated.rounded()))%"
            cpuFraction = estimated / 100.0
        }

        let level: Double
        switch mode {
        case .combinedSystem:
            let ramPct = Int(snapshot.memory.usagePercent.rounded())
            setText(subtitleLabel, "CPU \(cpuText) · RAM \(ramPct)%")
            level = max(cpuFraction, snapshot.memory.usedFraction * 0.92)
        case .cpuOnly:
            let load = String(format: "%.2f", snapshot.cpu.loadAverage1m)
            setText(subtitleLabel, "\(cpuText) · Load \(load) · \(snapshot.cpu.activeCores)c")
            level = cpuFraction
        }

        barMeter.level = CGFloat(min(1.0, max(0.0, level)))
        if level >= 0.88 {
            barMeter.activeColor = .systemRed
        } else if level >= 0.72 {
            barMeter.activeColor = .systemOrange
        } else {
            barMeter.activeColor = accent
        }

        setAccessibilityLabelIfChanged("\(titleLabel.stringValue), \(subtitleLabel.stringValue)")
    }

    override func layout() {
        super.layout()
        let midY = bounds.height * 0.5
        iconView.frame = CGRect(x: 2, y: (midY - 12).rounded(), width: 25, height: 24)
        let meterW: CGFloat = 30
        barMeter.frame = CGRect(x: bounds.width - meterW, y: (midY - 11).rounded(), width: meterW, height: 22)
        let textX: CGFloat = 38
        let textW = max(40, bounds.width - textX - meterW - 8)
        titleLabel.frame = CGRect(x: textX, y: 4, width: textW, height: 17)
        subtitleLabel.frame = CGRect(x: textX, y: 22, width: textW, height: 16)
    }
}

/// Ascending 5-bar signal/utilization visualizer matching the demo image aesthetic.
@MainActor
private final class SignalBarsView: NSView {
    private let barCount: Int
    var level: CGFloat = 0.5 { didSet { if level != oldValue { needsDisplay = true } } }
    var activeColor: NSColor = .systemPurple { didSet { if activeColor != oldValue { needsDisplay = true } } }
    var inactiveColor: NSColor = NSColor.white.withAlphaComponent(0.16) { didSet { if inactiveColor != oldValue { needsDisplay = true } } }

    override var isFlipped: Bool { true }

    init(barCount: Int = 5) {
        self.barCount = max(3, barCount)
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.setAllowsAntialiasing(true)
        ctx.setShouldAntialias(true)

        let gap: CGFloat = 2.5
        let barW = max(2.5, (bounds.width - gap * CGFloat(barCount - 1)) / CGFloat(barCount))
        let activeBars = level <= 0.02 ? 0 : max(1, Int(ceil(level * CGFloat(barCount))))

        for idx in 0..<barCount {
            let frac = CGFloat(idx + 1) / CGFloat(barCount)
            let h = max(5, bounds.height * (0.28 + 0.72 * frac))
            let x = CGFloat(idx) * (barW + gap)
            let y = bounds.height - h
            let rect = CGRect(x: x, y: y, width: barW, height: h)
            let path = CGPath(roundedRect: rect, cornerWidth: barW * 0.48, cornerHeight: barW * 0.48, transform: nil)
            let isLit = idx < activeBars
            if isLit {
                let brightnessBoost = CGFloat(idx) / CGFloat(max(1, barCount - 1))
                let color = activeColor.withAlphaComponent(0.76 + 0.24 * brightnessBoost)
                ctx.setFillColor(color.cgColor)
            } else {
                ctx.setFillColor(inactiveColor.cgColor)
            }
            ctx.addPath(path)
            ctx.fillPath()
        }
    }
}

// MARK: - Storage & Memory Bar Widgets

@MainActor
private final class BarMetricRowView: WidgetRowBaseView {
    enum Mode {
        case storage
        case memory
    }

    private let mode: Mode
    private let iconView = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let subtitleLabel = NSTextField(labelWithString: "")
    private let progressBar = GradientProgressBarView()

    init(widgetID: UUID, mode: Mode, frame: CGRect) {
        self.mode = mode
        super.init(widgetID: widgetID, frame: frame)
        clickAction = (mode == .storage) ? .openSystemSettings(.storage) : .openActivityMonitor
        toolTip = (mode == .storage) ? "Open Storage Settings" : "Open Activity Monitor"

        iconView.imageScaling = .scaleProportionallyDown
        addSubview(iconView)

        titleLabel.stringValue = (mode == .storage) ? "Storage" : "Memory"
        titleLabel.font = NSFont.systemFont(ofSize: 13, weight: .semibold)
        titleLabel.lineBreakMode = .byTruncatingTail
        addSubview(titleLabel)

        subtitleLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .regular)
        subtitleLabel.lineBreakMode = .byTruncatingTail
        addSubview(subtitleLabel)

        addSubview(progressBar)

        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityHelp(toolTip ?? "")
    }

    override func applyStyle(isDark: Bool, accent: NSColor, motionStyle: MotionStyle) {
        super.applyStyle(isDark: isDark, accent: accent, motionStyle: motionStyle)
        let symName = (mode == .storage) ? "internaldrive" : "memorychip"
        setSymbol(iconView, symName, pointSize: 19, weight: .regular)
        setTint(iconView, iconTintColor)
        titleLabel.textColor = primaryTextColor
        subtitleLabel.textColor = secondaryTextColor
        progressBar.trackColor = trackColor
        progressBar.accentColor = accent
    }

    override func update(with snapshot: SystemTelemetrySnapshot) {
        let fraction: Double
        switch mode {
        case .storage:
            let freeText = WidgetTelemetryFormatter.formatByteCapacity(snapshot.storage.freeBytes)
            let totalText = WidgetTelemetryFormatter.formatByteCapacity(snapshot.storage.totalBytes)
            setText(subtitleLabel, "\(freeText) free of \(totalText)")
            fraction = snapshot.storage.usedFraction
        case .memory:
            let usedText = WidgetTelemetryFormatter.formatMemoryBytes(snapshot.memory.usedBytes)
            let totalText = WidgetTelemetryFormatter.formatMemoryBytes(snapshot.memory.totalBytes)
            let pct = Int(snapshot.memory.usagePercent.rounded())
            setText(subtitleLabel, "\(usedText) / \(totalText) · \(pct)%")
            fraction = snapshot.memory.usedFraction
        }

        progressBar.fraction = CGFloat(fraction)
        if fraction >= 0.90 {
            progressBar.accentColor = .systemRed
        } else if fraction >= 0.80 {
            progressBar.accentColor = .systemOrange
        } else {
            progressBar.accentColor = accent
        }

        setAccessibilityLabelIfChanged("\(titleLabel.stringValue), \(subtitleLabel.stringValue)")
    }

    override func layout() {
        super.layout()
        iconView.frame = CGRect(x: 2, y: 6, width: 25, height: 24)
        let textX: CGFloat = 38
        let textW = max(40, bounds.width - textX)
        titleLabel.frame = CGRect(x: textX, y: 2, width: textW, height: 17)
        subtitleLabel.frame = CGRect(x: textX, y: 19, width: textW, height: 16)
        progressBar.frame = CGRect(x: textX, y: 41, width: textW, height: 7)
    }
}

@MainActor
private final class GradientProgressBarView: NSView {
    var fraction: CGFloat = 0.5 { didSet { if fraction != oldValue { needsLayout = true } } }
    var trackColor: NSColor = NSColor.white.withAlphaComponent(0.15) {
        didSet { if trackColor != oldValue { trackLayer.backgroundColor = trackColor.cgColor } }
    }
    var accentColor: NSColor = .systemPurple {
        didSet { if accentColor != oldValue { updateGradientColors() } }
    }

    private let trackLayer = CALayer()
    private let fillLayer = CAGradientLayer()

    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.masksToBounds = false

        layer?.addSublayer(trackLayer)
        fillLayer.startPoint = CGPoint(x: 0, y: 0.5)
        fillLayer.endPoint = CGPoint(x: 1, y: 0.5)
        layer?.addSublayer(fillLayer)
        updateGradientColors()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func updateGradientColors() {
        let lightStart = accentColor.blended(withFraction: 0.42, of: .white) ?? accentColor
        fillLayer.colors = [lightStart.cgColor, accentColor.cgColor]
    }

    override func layout() {
        super.layout()
        let h = bounds.height
        let radius = h * 0.5
        let clamped = min(1.0, max(0.0, fraction))
        let fillW = clamped <= 0.005 ? 0 : max(h, bounds.width * clamped)

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        trackLayer.frame = bounds
        trackLayer.cornerRadius = radius
        trackLayer.backgroundColor = trackColor.cgColor
        fillLayer.frame = CGRect(x: 0, y: 0, width: fillW, height: h)
        fillLayer.cornerRadius = radius
        CATransaction.commit()
    }
}

// MARK: - Network Speed Widget

@MainActor
private final class NetworkWidgetRowView: WidgetRowBaseView {
    private let iconView = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "Network")
    private let subtitleLabel = NSTextField(labelWithString: "")
    private let meter = SignalBarsView(barCount: 4)

    override init(widgetID: UUID, frame: CGRect) {
        super.init(widgetID: widgetID, frame: frame)
        clickAction = .openSystemSettings(.network)
        toolTip = "Open Network Settings"

        iconView.imageScaling = .scaleProportionallyDown
        addSubview(iconView)

        titleLabel.font = NSFont.systemFont(ofSize: 13, weight: .semibold)
        titleLabel.lineBreakMode = .byTruncatingTail
        addSubview(titleLabel)

        subtitleLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .regular)
        subtitleLabel.lineBreakMode = .byTruncatingTail
        addSubview(subtitleLabel)

        addSubview(meter)

        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityHelp("Opens Network Settings")
    }

    override func applyStyle(isDark: Bool, accent: NSColor, motionStyle: MotionStyle) {
        super.applyStyle(isDark: isDark, accent: accent, motionStyle: motionStyle)
        titleLabel.textColor = primaryTextColor
        subtitleLabel.textColor = secondaryTextColor
        meter.inactiveColor = trackColor
        meter.activeColor = accent
    }

    override func update(with snapshot: SystemTelemetrySnapshot) {
        let net = snapshot.network
        setSymbol(iconView, net.interfaceKind.symbolName, pointSize: 18, weight: .regular)
        setTint(iconView, net.isConnected ? iconTintColor : secondaryTextColor)

        setText(titleLabel, net.isConnected ? net.interfaceKind.displayName : "Network")
        if !net.isConnected {
            setText(subtitleLabel, "Offline")
            meter.level = 0
        } else if let down = net.downloadBytesPerSec, let up = net.uploadBytesPerSec {
            let downStr = WidgetTelemetryFormatter.formatNetworkSpeed(down)
            let upStr = WidgetTelemetryFormatter.formatNetworkSpeed(up)
            setText(subtitleLabel, "↓ \(downStr) · ↑ \(upStr)")
            // Logarithmic activity scaling (1 KB/s -> ~0.25, 100 KB/s -> ~0.55, 10 MB/s -> ~1.0).
            let totalBytes = max(0, down + up)
            let logLevel = totalBytes < 512 ? 0.0 : min(1.0, max(0.15, log10(totalBytes / 500.0) / 4.5))
            meter.level = CGFloat(logLevel)
        } else {
            setText(subtitleLabel, "Connected · Measuring…")
            meter.level = 0.2
        }

        let tip = net.localIPAddress.map { "Open Network Settings (\($0))" } ?? "Open Network Settings"
        if toolTip != tip {
            toolTip = tip
        }
        setAccessibilityLabelIfChanged("\(titleLabel.stringValue), \(subtitleLabel.stringValue)")
    }

    override func layout() {
        super.layout()
        let midY = bounds.height * 0.5
        iconView.frame = CGRect(x: 2, y: (midY - 12).rounded(), width: 25, height: 24)
        let meterW: CGFloat = 24
        meter.frame = CGRect(x: bounds.width - meterW, y: (midY - 10).rounded(), width: meterW, height: 20)
        let textX: CGFloat = 38
        let textW = max(40, bounds.width - textX - meterW - 6)
        titleLabel.frame = CGRect(x: textX, y: 4, width: textW, height: 17)
        subtitleLabel.frame = CGRect(x: textX, y: 22, width: textW, height: 16)
    }
}

// MARK: - Interactive Sound / Audio Widget

@MainActor
private final class AudioWidgetRowView: WidgetRowBaseView {
    private let muteButton = NSButton()
    private let titleLabel = NSTextField(labelWithString: "Sound")
    private let subtitleLabel = NSTextField(labelWithString: "")
    private let volumeBar = GradientProgressBarView()
    private var canSetVolume = false
    private var isScrubbing = false
    private var lastSentVolume: Float?
    private var currentVolume: Float = 0

    override init(widgetID: UUID, frame: CGRect) {
        super.init(widgetID: widgetID, frame: frame)
        // Clicking the header area opens Sound settings; clicking speaker mutes; dragging bar sets volume.
        clickAction = .openSystemSettings(.sound)
        toolTip = "Click icon to mute, drag bar to adjust volume"

        muteButton.isBordered = false
        muteButton.imagePosition = .imageOnly
        muteButton.target = self
        muteButton.action = #selector(didTapMute)
        muteButton.toolTip = "Mute / Unmute"
        addSubview(muteButton)

        titleLabel.font = NSFont.systemFont(ofSize: 13, weight: .semibold)
        titleLabel.lineBreakMode = .byTruncatingTail
        addSubview(titleLabel)

        subtitleLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .regular)
        subtitleLabel.lineBreakMode = .byTruncatingTail
        addSubview(subtitleLabel)

        addSubview(volumeBar)

        setAccessibilityElement(true)
        setAccessibilityRole(.slider)
        setAccessibilityHelp("Adjusts system output volume")
    }

    @objc private func didTapMute() {
        onAction?(.toggleAudioMute)
    }

    override func applyStyle(isDark: Bool, accent: NSColor, motionStyle: MotionStyle) {
        super.applyStyle(isDark: isDark, accent: accent, motionStyle: motionStyle)
        titleLabel.textColor = primaryTextColor
        subtitleLabel.textColor = secondaryTextColor
        volumeBar.trackColor = trackColor
        volumeBar.accentColor = accent
    }

    override func update(with snapshot: SystemTelemetrySnapshot) {
        let audio = snapshot.audio
        canSetVolume = audio.isAvailable && audio.canSetVolume
        currentVolume = audio.volume

        let image = WidgetSymbolCache.image(audio.symbolName, pointSize: 18, weight: .medium, accessibilityDescription: "Sound")
        if muteButton.image !== image {
            muteButton.image = image
        }
        let tint = audio.isMuted ? secondaryTextColor : iconTintColor
        if muteButton.contentTintColor != tint {
            muteButton.contentTintColor = tint
        }
        muteButton.isEnabled = audio.isAvailable

        // While the user drags the bar, keep the bar under their finger instead of snapping to an older tick.
        if !isScrubbing {
            volumeBar.fraction = audio.isAvailable ? CGFloat(audio.volume) : 0
        }
        if !audio.isAvailable {
            setText(subtitleLabel, "No Output Device")
            volumeBar.accentColor = .systemGray
        } else if audio.isMuted {
            setText(subtitleLabel, "Muted · \(audio.deviceName)")
            volumeBar.accentColor = .systemGray
        } else {
            setText(subtitleLabel, "\(audio.percentage)% · \(audio.deviceName)")
            volumeBar.accentColor = accent
        }

        setAccessibilityLabelIfChanged("Sound, \(audio.deviceName)")
        let value = "\(audio.isMuted ? 0 : audio.percentage)%"
        if (accessibilityValue() as? String) != value {
            setAccessibilityValue(value)
        }
    }

    override func resetInteractionState() {
        super.resetInteractionState()
        isScrubbing = false
        lastSentVolume = nil
    }

    // VoiceOver: the row is a slider; increment/decrement step like the keyboard volume keys (1/16).
    override func accessibilityPerformIncrement() -> Bool {
        guard canSetVolume else { return false }
        onAction?(.setAudioVolume(min(1, currentVolume + 1.0 / 16.0)))
        return true
    }

    override func accessibilityPerformDecrement() -> Bool {
        guard canSetVolume else { return false }
        onAction?(.setAudioVolume(max(0, currentVolume - 1.0 / 16.0)))
        return true
    }

    override func accessibilityPerformPress() -> Bool {
        onAction?(.toggleAudioMute)
        return true
    }

    override func mouseDown(with event: NSEvent) {
        let local = convert(event.locationInWindow, from: nil)
        let barHitRect = volumeBar.frame.insetBy(dx: -4, dy: -8)
        if canSetVolume && barHitRect.contains(local) {
            isScrubbing = true
            lastSentVolume = nil
            scrubVolume(at: local)
            return
        }
        super.mouseDown(with: event)
    }

    override func mouseDragged(with event: NSEvent) {
        if isScrubbing {
            scrubVolume(at: convert(event.locationInWindow, from: nil))
            return
        }
        super.mouseDragged(with: event)
    }

    override func mouseUp(with event: NSEvent) {
        if isScrubbing {
            scrubVolume(at: convert(event.locationInWindow, from: nil), force: true)
            isScrubbing = false
            lastSentVolume = nil
            return
        }
        super.mouseUp(with: event)
    }

    /// Drags fire at display rate; only touch CoreAudio when the volume moved by at least half a percent
    /// (always on release) so scrubbing stays smooth without flooding the audio HAL.
    private func scrubVolume(at local: CGPoint, force: Bool = false) {
        guard volumeBar.frame.width > 1 else { return }
        let ratio = Float(min(1, max(0, (local.x - volumeBar.frame.minX) / volumeBar.frame.width)))
        volumeBar.fraction = CGFloat(ratio)
        if !force, let last = lastSentVolume, abs(last - ratio) < 0.005 {
            return
        }
        lastSentVolume = ratio
        onAction?(.setAudioVolume(ratio))
    }

    override func layout() {
        super.layout()
        muteButton.frame = CGRect(x: 0, y: 4, width: 28, height: 28)
        let textX: CGFloat = 38
        let textW = max(40, bounds.width - textX)
        titleLabel.frame = CGRect(x: textX, y: 2, width: textW, height: 17)
        subtitleLabel.frame = CGRect(x: textX, y: 19, width: textW, height: 16)
        volumeBar.frame = CGRect(x: textX, y: 41, width: textW, height: 7)
    }
}

// MARK: - Clock & Date Widget

@MainActor
private final class ClockWidgetRowView: WidgetRowBaseView {
    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .none
        f.timeStyle = .short
        return f
    }()

    private static let dateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.setLocalizedDateFormatFromTemplate("EEEMMMd")
        return f
    }()

    private let iconView = NSImageView()
    private let timeLabel = NSTextField(labelWithString: "")
    private let dateLabel = NSTextField(labelWithString: "")

    override init(widgetID: UUID, frame: CGRect) {
        super.init(widgetID: widgetID, frame: frame)
        clickAction = .openCalendar
        toolTip = "Open Calendar"

        iconView.imageScaling = .scaleProportionallyDown
        addSubview(iconView)

        timeLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 16, weight: .semibold)
        timeLabel.lineBreakMode = .byTruncatingTail
        addSubview(timeLabel)

        dateLabel.font = NSFont.systemFont(ofSize: 11.5, weight: .regular)
        dateLabel.lineBreakMode = .byTruncatingTail
        addSubview(dateLabel)

        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityHelp("Opens Calendar")
    }

    override func applyStyle(isDark: Bool, accent: NSColor, motionStyle: MotionStyle) {
        super.applyStyle(isDark: isDark, accent: accent, motionStyle: motionStyle)
        setSymbol(iconView, "clock", pointSize: 19, weight: .regular)
        setTint(iconView, iconTintColor)
        timeLabel.textColor = primaryTextColor
        dateLabel.textColor = secondaryTextColor
    }

    override func update(with snapshot: SystemTelemetrySnapshot) {
        let timeStr = Self.timeFormatter.string(from: snapshot.timestamp)
        let dateStr = Self.dateFormatter.string(from: snapshot.timestamp)
        setText(timeLabel, timeStr)
        setText(dateLabel, dateStr)
        setAccessibilityLabelIfChanged("Clock, \(timeStr), \(dateStr)")
    }

    override func layout() {
        super.layout()
        let midY = bounds.height * 0.5
        iconView.frame = CGRect(x: 2, y: (midY - 12).rounded(), width: 25, height: 24)
        let textX: CGFloat = 38
        let textW = max(40, bounds.width - textX)
        timeLabel.frame = CGRect(x: textX, y: 4, width: textW, height: 20)
        dateLabel.frame = CGRect(x: textX, y: 24, width: textW, height: 16)
    }
}

// MARK: - Uptime & Thermal Status Widget

@MainActor
private final class UptimeWidgetRowView: WidgetRowBaseView {
    private let iconView = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "System Status")
    private let subtitleLabel = NSTextField(labelWithString: "")
    private let badgeContainer = NSView()
    private let badgeLabel = NSTextField(labelWithString: "")

    override init(widgetID: UUID, frame: CGRect) {
        super.init(widgetID: widgetID, frame: frame)
        clickAction = .openSystemSettings(.about)
        toolTip = "Open About This Mac"

        iconView.imageScaling = .scaleProportionallyDown
        addSubview(iconView)

        titleLabel.font = NSFont.systemFont(ofSize: 13, weight: .semibold)
        titleLabel.lineBreakMode = .byTruncatingTail
        addSubview(titleLabel)

        subtitleLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .regular)
        subtitleLabel.lineBreakMode = .byTruncatingTail
        addSubview(subtitleLabel)

        badgeContainer.wantsLayer = true
        badgeContainer.layer?.cornerRadius = 6
        addSubview(badgeContainer)

        badgeLabel.font = NSFont.systemFont(ofSize: 10, weight: .semibold)
        badgeLabel.alignment = .center
        badgeContainer.addSubview(badgeLabel)

        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityHelp("Opens About This Mac")
    }

    override func applyStyle(isDark: Bool, accent: NSColor, motionStyle: MotionStyle) {
        super.applyStyle(isDark: isDark, accent: accent, motionStyle: motionStyle)
        setSymbol(iconView, "bolt.heart", pointSize: 18, weight: .regular)
        titleLabel.textColor = primaryTextColor
        subtitleLabel.textColor = secondaryTextColor
    }

    private static let nominalGreen = NSColor(red: 0.24, green: 0.84, blue: 0.50, alpha: 1.0)

    override func update(with snapshot: SystemTelemetrySnapshot) {
        let up = snapshot.uptime
        let uptimeStr = WidgetTelemetryFormatter.formatUptime(up.uptimeSeconds)
        let appSuffix = up.runningAppCount == 1 ? "1 app" : "\(up.runningAppCount) apps"
        setText(subtitleLabel, "Up \(uptimeStr) · \(appSuffix)")

        let badgeColor: NSColor
        switch up.thermalState {
        case .nominal:
            badgeColor = Self.nominalGreen
        case .fair:
            badgeColor = .systemYellow
        case .serious:
            badgeColor = .systemOrange
        case .critical:
            badgeColor = .systemRed
        @unknown default:
            badgeColor = .systemGreen
        }
        setTint(iconView, up.thermalState == .nominal ? iconTintColor : badgeColor)
        let badgeText = up.isLowPowerMode ? "Low" : up.thermalDisplayName
        let badgeChanged = badgeLabel.stringValue != badgeText
        setText(badgeLabel, badgeText)
        if badgeLabel.textColor != badgeColor {
            badgeLabel.textColor = badgeColor
        }
        badgeContainer.layer?.backgroundColor = badgeColor.withAlphaComponent(isDark ? 0.18 : 0.14).cgColor

        setAccessibilityLabelIfChanged("System Status, \(subtitleLabel.stringValue), thermal \(up.thermalDisplayName)")
        if badgeChanged {
            needsLayout = true
        }
    }

    override func layout() {
        super.layout()
        let midY = bounds.height * 0.5
        iconView.frame = CGRect(x: 2, y: (midY - 12).rounded(), width: 25, height: 24)
        badgeLabel.sizeToFit()
        let badgeW = max(44, ceil(badgeLabel.frame.width) + 12)
        let badgeH: CGFloat = 19
        badgeContainer.frame = CGRect(x: bounds.width - badgeW, y: (midY - badgeH * 0.5).rounded(), width: badgeW, height: badgeH)
        let textH = ceil(badgeLabel.frame.height)
        badgeLabel.frame = CGRect(x: 0, y: ((badgeH - textH) * 0.5).rounded(), width: badgeW, height: textH)

        let textX: CGFloat = 38
        let textW = max(40, bounds.width - textX - badgeW - 6)
        titleLabel.frame = CGRect(x: textX, y: 4, width: textW, height: 17)
        subtitleLabel.frame = CGRect(x: textX, y: 22, width: textW, height: 16)
    }
}

// MARK: - Quick Controls Bottom Icon Strip (Displays, Sound Mute, Network, Bluetooth, Settings)

@MainActor
private final class QuickControlsRowView: WidgetRowBaseView {
    private let dividerLayer = CALayer()
    private let displaysButton = QuickIconButton(toolTip: "Display Settings")
    private let soundButton = QuickIconButton(toolTip: "Mute / Unmute Sound")
    private let networkButton = QuickIconButton(toolTip: "Network Settings")
    private let bluetoothButton = QuickIconButton(toolTip: "Bluetooth Settings")
    private let moreButton = QuickIconButton(toolTip: "Customize Widgets…")

    private var buttons: [QuickIconButton] {
        [displaysButton, soundButton, networkButton, bluetoothButton, moreButton]
    }

    override init(widgetID: UUID, frame: CGRect) {
        super.init(widgetID: widgetID, frame: frame)
        clickAction = nil

        layer?.addSublayer(dividerLayer)

        displaysButton.onClick = { [weak self] in self?.onAction?(.openSystemSettings(.displays)) }
        soundButton.onClick = { [weak self] in self?.onAction?(.toggleAudioMute) }
        networkButton.onClick = { [weak self] in self?.onAction?(.openSystemSettings(.network)) }
        bluetoothButton.onClick = { [weak self] in self?.onAction?(.openSystemSettings(.bluetooth)) }
        moreButton.onClick = { [weak self] in self?.onAction?(.openOrbitalWidgetsSettings) }

        for btn in buttons {
            addSubview(btn)
        }
    }

    override func applyStyle(isDark: Bool, accent: NSColor, motionStyle: MotionStyle) {
        super.applyStyle(isDark: isDark, accent: accent, motionStyle: motionStyle)
        dividerLayer.backgroundColor = (isDark
            ? NSColor.white.withAlphaComponent(0.11)
            : NSColor.black.withAlphaComponent(0.08)).cgColor

        displaysButton.setIcon(WidgetSymbolCache.image("sun.max", pointSize: 15, weight: .regular, accessibilityDescription: "Displays"))
        bluetoothButton.setIcon(OrbitalSymbols.bluetoothTemplateIcon(pointSize: 16))
        moreButton.setIcon(WidgetSymbolCache.image("ellipsis", pointSize: 15, weight: .regular, accessibilityDescription: "Customize Widgets"))

        for btn in buttons {
            btn.applyStyle(isDark: isDark, accent: accent)
        }
    }

    override func update(with snapshot: SystemTelemetrySnapshot) {
        let soundSymbol = (!snapshot.audio.isAvailable || snapshot.audio.isMuted) ? "speaker.slash" : "speaker.wave.2"
        soundButton.setIcon(WidgetSymbolCache.image(soundSymbol, pointSize: 15, weight: .regular, accessibilityDescription: "Sound"))
        soundButton.isHighlightedState = snapshot.audio.isAvailable && snapshot.audio.isMuted
        soundButton.isDimmedState = !snapshot.audio.isAvailable
        let soundTip: String
        if !snapshot.audio.isAvailable {
            soundTip = "No Audio Output Device"
        } else {
            soundTip = snapshot.audio.isMuted ? "Unmute Sound" : "Mute Sound (\(snapshot.audio.percentage)%)"
        }
        soundButton.setHelpText(soundTip)

        let netSymbol = snapshot.network.isConnected ? snapshot.network.interfaceKind.symbolName : "wifi.slash"
        networkButton.setIcon(WidgetSymbolCache.image(netSymbol, pointSize: 15, weight: .regular, accessibilityDescription: "Network"))
        networkButton.isDimmedState = !snapshot.network.isConnected
    }

    override func resetInteractionState() {
        super.resetInteractionState()
        buttons.forEach { $0.resetInteractionState() }
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        dividerLayer.frame = CGRect(x: 0, y: 1, width: bounds.width, height: 0.75)
        CATransaction.commit()

        let list = buttons
        let count = CGFloat(list.count)
        let cellW = bounds.width / max(1, count)
        let btnSize: CGFloat = 30
        let y = (bounds.height - btnSize + 4) * 0.5
        for (idx, btn) in list.enumerated() {
            let x = (CGFloat(idx) * cellW + (cellW - btnSize) * 0.5).rounded()
            btn.frame = CGRect(x: x, y: y.rounded(), width: btnSize, height: btnSize)
        }
    }
}

@MainActor
private final class QuickIconButton: NSView {
    var onClick: (() -> Void)?
    var isHighlightedState: Bool = false { didSet { if isHighlightedState != oldValue { refreshColors() } } }
    var isDimmedState: Bool = false { didSet { if isDimmedState != oldValue { refreshColors() } } }

    private let bgLayer = CALayer()
    private let iconView = NSImageView()
    private var trackingArea: NSTrackingArea?
    private var isHovered = false
    private var isPressed = false
    private var isDark = true
    private var accent: NSColor = .controlAccentColor

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    init(toolTip: String) {
        super.init(frame: .zero)
        self.toolTip = toolTip
        wantsLayer = true

        bgLayer.cornerRadius = 8
        layer?.addSublayer(bgLayer)

        iconView.imageScaling = .scaleProportionallyDown
        addSubview(iconView)

        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(toolTip)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func setIcon(_ image: NSImage?) {
        if iconView.image !== image {
            iconView.image = image
        }
    }

    /// Keeps the tooltip and VoiceOver label in sync (e.g. "Mute Sound (40%)" / "Unmute Sound").
    func setHelpText(_ text: String) {
        if toolTip != text {
            toolTip = text
            setAccessibilityLabel(text)
        }
    }

    func resetInteractionState() {
        guard isHovered || isPressed else { return }
        isHovered = false
        isPressed = false
        refreshColors()
    }

    func applyStyle(isDark: Bool, accent: NSColor) {
        self.isDark = isDark
        self.accent = accent
        refreshColors()
    }

    private func refreshColors() {
        let tint: NSColor
        if isHighlightedState {
            tint = accent
        } else if isDimmedState {
            tint = isDark ? NSColor.white.withAlphaComponent(0.38) : NSColor(white: 0.42, alpha: 0.55)
        } else {
            tint = isDark ? NSColor.white.withAlphaComponent(0.88) : NSColor(white: 0.16, alpha: 0.86)
        }
        iconView.contentTintColor = tint

        if isPressed {
            bgLayer.backgroundColor = (isDark ? NSColor.white.withAlphaComponent(0.18) : NSColor.black.withAlphaComponent(0.12)).cgColor
        } else if isHovered {
            bgLayer.backgroundColor = (isDark ? NSColor.white.withAlphaComponent(0.11) : NSColor.black.withAlphaComponent(0.07)).cgColor
        } else if isHighlightedState {
            bgLayer.backgroundColor = accent.withAlphaComponent(isDark ? 0.18 : 0.14).cgColor
        } else {
            bgLayer.backgroundColor = NSColor.clear.cgColor
        }
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        bgLayer.frame = bounds
        bgLayer.cornerRadius = bounds.height * 0.5
        CATransaction.commit()
        let dim: CGFloat = 18
        iconView.frame = CGRect(
            x: (bounds.width - dim) * 0.5,
            y: (bounds.height - dim) * 0.5,
            width: dim,
            height: dim
        )
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingArea { removeTrackingArea(existing) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        refreshColors()
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        isPressed = false
        refreshColors()
    }

    override func mouseDown(with event: NSEvent) {
        isPressed = true
        refreshColors()
    }

    override func mouseUp(with event: NSEvent) {
        let wasPressed = isPressed
        isPressed = false
        refreshColors()
        if wasPressed && bounds.contains(convert(event.locationInWindow, from: nil)) {
            onClick?()
        }
    }

    override func accessibilityPerformPress() -> Bool {
        onClick?()
        return true
    }
}

// MARK: - Symbol Image Cache

/// Telemetry ticks swap between a handful of SF Symbols; cache the configured images so live updates
/// reuse them (and can cheaply detect "unchanged") instead of allocating fresh `NSImage`s every second.
@MainActor
enum WidgetSymbolCache {
    private struct Key: Hashable {
        let name: String
        let pointSize: CGFloat
        let weight: CGFloat
    }

    private static var images: [Key: NSImage] = [:]

    static func image(_ name: String, pointSize: CGFloat, weight: NSFont.Weight, accessibilityDescription: String? = nil) -> NSImage? {
        let key = Key(name: name, pointSize: pointSize, weight: weight.rawValue)
        if let cached = images[key] {
            return cached
        }
        guard let image = NSImage(systemSymbolName: name, accessibilityDescription: accessibilityDescription)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: pointSize, weight: weight)) else {
            return nil
        }
        // The key space is a small fixed set of widget symbols, so this stays tiny; guard anyway.
        if images.count > 128 {
            images.removeAll(keepingCapacity: true)
        }
        images[key] = image
        return image
    }

    static func removeAll() {
        images.removeAll()
    }

    static var countForTesting: Int { images.count }
}
