import Foundation

public enum ThemeMode: String, Codable, CaseIterable, Hashable, Sendable {
    case adaptive
    case light
    case dark

    public var displayName: String {
        switch self {
        case .adaptive: return "Adaptive (System)"
        case .light: return "Light"
        case .dark: return "Dark"
        }
    }
}

public enum OpeningPosition: String, Codable, CaseIterable, Hashable, Sendable {
    case cursor
    case displayCenter

    public var displayName: String {
        switch self {
        case .cursor: return "Around Cursor"
        case .displayCenter: return "Display Centre"
        }
    }
}

/// Highlight / selection colour used by the launcher. `.system` follows the macOS accent colour.
public enum LauncherAccent: String, Codable, CaseIterable, Hashable, Sendable {
    case system
    case blue
    case purple
    case pink
    case red
    case orange
    case yellow
    case green
    case graphite

    public var displayName: String {
        switch self {
        case .system: return "System Accent"
        case .blue: return "Blue"
        case .purple: return "Purple"
        case .pink: return "Pink"
        case .red: return "Red"
        case .orange: return "Orange"
        case .yellow: return "Yellow"
        case .green: return "Green"
        case .graphite: return "Graphite"
        }
    }
}

/// How the launcher disc's background is drawn.
public enum BackdropStyle: String, Codable, CaseIterable, Hashable, Sendable {
    /// Translucent native material (the original look).
    case glass
    /// Translucent material washed with the accent colour.
    case tinted
    /// Opaque surface (also used automatically when macOS Reduce Transparency is on).
    case solid

    public var displayName: String {
        switch self {
        case .glass: return "Glass"
        case .tinted: return "Tinted"
        case .solid: return "Solid"
        }
    }
}

/// Entrance animation used when motion is not reduced.
public enum EntranceStyle: String, Codable, CaseIterable, Hashable, Sendable {
    /// Icons spring outward from the centre, ring by ring.
    case bloom
    /// The whole disc scales up and fades in.
    case zoom

    public var displayName: String {
        switch self {
        case .bloom: return "Bloom"
        case .zoom: return "Zoom"
        }
    }
}

/// How folder pages are sized relative to the main (root) ring.
public enum FolderSizing: String, Codable, CaseIterable, Identifiable, Hashable, Sendable {
    /// Each folder is sized to fit its own contents, so small folders open as a smaller disc.
    case fitContents
    /// Folders are never smaller than the main ring and place their rings on the main ring's tracks.
    /// A folder that needs more room than the main ring still grows to fit.
    case matchMainRing

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .fitContents: return "Fit Contents"
        case .matchMainRing: return "Match Main Ring"
        }
    }
}

public struct BehaviorConfiguration: Codable, Equatable, Hashable, Sendable {
    public var openingPosition: OpeningPosition
    public var resetToRootOnDismiss: Bool
    public var showTooltips: Bool
    /// When on, shortcut tooltips also display the destination domain or short path (e.g. "Facebook · facebook.com").
    public var showShortcutDestinationsInTooltips: Bool
    /// When on, any point on the disc selects the nearest icon (no dead zones between icons).
    public var magneticSelection: Bool
    /// When on, the launcher stays on screen after opening an app, website, or file so several can be opened in a row.
    /// Off by default: opening an item closes the launcher.
    public var keepOpenAfterLaunch: Bool

    public static let `default` = BehaviorConfiguration(
        openingPosition: .cursor,
        resetToRootOnDismiss: true,
        showTooltips: true,
        showShortcutDestinationsInTooltips: true,
        magneticSelection: true,
        keepOpenAfterLaunch: false
    )

    public init(
        openingPosition: OpeningPosition = .cursor,
        resetToRootOnDismiss: Bool = true,
        showTooltips: Bool = true,
        showShortcutDestinationsInTooltips: Bool = true,
        magneticSelection: Bool = true,
        keepOpenAfterLaunch: Bool = false
    ) {
        self.openingPosition = openingPosition
        self.resetToRootOnDismiss = resetToRootOnDismiss
        self.showTooltips = showTooltips
        self.showShortcutDestinationsInTooltips = showShortcutDestinationsInTooltips
        self.magneticSelection = magneticSelection
        self.keepOpenAfterLaunch = keepOpenAfterLaunch
    }

    enum CodingKeys: String, CodingKey {
        case openingPosition
        case resetToRootOnDismiss
        case showTooltips
        case showShortcutDestinationsInTooltips
        case magneticSelection
        case keepOpenAfterLaunch
    }

    /// Every field falls back to its default when missing or unrecognised, so configurations written by older
    /// (or newer) Orbital versions keep loading instead of being treated as corrupted.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = BehaviorConfiguration.default
        self.openingPosition = (try? c.decodeIfPresent(OpeningPosition.self, forKey: .openingPosition)) ?? d.openingPosition
        self.resetToRootOnDismiss = (try? c.decodeIfPresent(Bool.self, forKey: .resetToRootOnDismiss)) ?? d.resetToRootOnDismiss
        self.showTooltips = (try? c.decodeIfPresent(Bool.self, forKey: .showTooltips)) ?? d.showTooltips
        self.showShortcutDestinationsInTooltips = (try? c.decodeIfPresent(Bool.self, forKey: .showShortcutDestinationsInTooltips)) ?? d.showShortcutDestinationsInTooltips
        self.magneticSelection = (try? c.decodeIfPresent(Bool.self, forKey: .magneticSelection)) ?? d.magneticSelection
        self.keepOpenAfterLaunch = (try? c.decodeIfPresent(Bool.self, forKey: .keepOpenAfterLaunch)) ?? d.keepOpenAfterLaunch
    }
}

public struct AppearanceConfiguration: Codable, Equatable, Hashable, Sendable {
    public var iconSize: Double
    public var minimumItemSpacing: Double
    public var ringSpacing: Double
    public var startingAngleDegrees: Double
    public var opacity: Double
    public var theme: ThemeMode
    public var animationsEnabled: Bool
    public var reduceMotion: Bool
    public var hoverScale: Double
    public var accent: LauncherAccent
    public var backdropStyle: BackdropStyle
    public var entranceStyle: EntranceStyle
    public var showRingGuides: Bool
    public var showRunningIndicators: Bool
    public var folderSizing: FolderSizing

    public static let iconSizeRange: ClosedRange<Double> = 28...96
    public static let minimumItemSpacingRange: ClosedRange<Double> = 4...48
    public static let ringSpacingRange: ClosedRange<Double> = 6...72
    public static let startingAngleRange: ClosedRange<Double> = -360...360
    public static let opacityRange: ClosedRange<Double> = 0.35...1.0
    public static let hoverScaleRange: ClosedRange<Double> = 1.0...1.20

    /// Maps any stored angle (valid range −360…360) onto the −180…180 range the Settings sliders show,
    /// so e.g. a stored 270° appears as the equivalent −90° instead of a slider pinned at 180°.
    public static func normalizedSliderAngle(_ degrees: Double) -> Double {
        guard degrees.isFinite else { return 0 }
        var angle = degrees.truncatingRemainder(dividingBy: 360)
        if angle > 180 { angle -= 360 }
        if angle < -180 { angle += 360 }
        return angle
    }

    public static let `default` = AppearanceConfiguration()

    public init(
        iconSize: Double = 48,
        minimumItemSpacing: Double = 14,
        ringSpacing: Double = 18,
        startingAngleDegrees: Double = 0,
        opacity: Double = 0.92,
        theme: ThemeMode = .adaptive,
        animationsEnabled: Bool = true,
        reduceMotion: Bool = false,
        hoverScale: Double = 1.10,
        accent: LauncherAccent = .system,
        backdropStyle: BackdropStyle = .glass,
        entranceStyle: EntranceStyle = .bloom,
        showRingGuides: Bool = true,
        showRunningIndicators: Bool = true,
        folderSizing: FolderSizing = .fitContents
    ) {
        self.iconSize = iconSize
        self.minimumItemSpacing = minimumItemSpacing
        self.ringSpacing = ringSpacing
        self.startingAngleDegrees = startingAngleDegrees
        self.opacity = opacity
        self.theme = theme
        self.animationsEnabled = animationsEnabled
        self.reduceMotion = reduceMotion
        self.hoverScale = hoverScale
        self.accent = accent
        self.backdropStyle = backdropStyle
        self.entranceStyle = entranceStyle
        self.showRingGuides = showRingGuides
        self.showRunningIndicators = showRunningIndicators
        self.folderSizing = folderSizing
    }

    enum CodingKeys: String, CodingKey {
        case iconSize
        case minimumItemSpacing
        case ringSpacing
        case startingAngleDegrees
        case opacity
        case theme
        case animationsEnabled
        case reduceMotion
        case hoverScale
        case accent
        case backdropStyle
        case entranceStyle
        case showRingGuides
        case showRunningIndicators
        case folderSizing
    }

    /// Numeric fields keep strict type decoding (range problems are fixed by `ConfigurationRepair`), while enum and
    /// boolean style options fall back to defaults when missing or unrecognised (e.g. an accent added in a newer build).
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = AppearanceConfiguration.default
        self.iconSize = try c.decodeIfPresent(Double.self, forKey: .iconSize) ?? d.iconSize
        self.minimumItemSpacing = try c.decodeIfPresent(Double.self, forKey: .minimumItemSpacing) ?? d.minimumItemSpacing
        self.ringSpacing = try c.decodeIfPresent(Double.self, forKey: .ringSpacing) ?? d.ringSpacing
        self.startingAngleDegrees = try c.decodeIfPresent(Double.self, forKey: .startingAngleDegrees) ?? d.startingAngleDegrees
        self.opacity = try c.decodeIfPresent(Double.self, forKey: .opacity) ?? d.opacity
        self.theme = (try? c.decodeIfPresent(ThemeMode.self, forKey: .theme)) ?? d.theme
        self.animationsEnabled = (try? c.decodeIfPresent(Bool.self, forKey: .animationsEnabled)) ?? d.animationsEnabled
        self.reduceMotion = (try? c.decodeIfPresent(Bool.self, forKey: .reduceMotion)) ?? d.reduceMotion
        self.hoverScale = try c.decodeIfPresent(Double.self, forKey: .hoverScale) ?? d.hoverScale
        self.accent = (try? c.decodeIfPresent(LauncherAccent.self, forKey: .accent)) ?? d.accent
        self.backdropStyle = (try? c.decodeIfPresent(BackdropStyle.self, forKey: .backdropStyle)) ?? d.backdropStyle
        self.entranceStyle = (try? c.decodeIfPresent(EntranceStyle.self, forKey: .entranceStyle)) ?? d.entranceStyle
        self.showRingGuides = (try? c.decodeIfPresent(Bool.self, forKey: .showRingGuides)) ?? d.showRingGuides
        self.showRunningIndicators = (try? c.decodeIfPresent(Bool.self, forKey: .showRunningIndicators)) ?? d.showRunningIndicators
        self.folderSizing = (try? c.decodeIfPresent(FolderSizing.self, forKey: .folderSizing)) ?? d.folderSizing
    }
}

/// One-click geometry presets shown in Appearance settings.
public enum LayoutPreset: String, CaseIterable, Identifiable, Sendable {
    case compact
    case balanced
    case spacious

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .compact: return "Compact"
        case .balanced: return "Balanced"
        case .spacious: return "Spacious"
        }
    }

    public var symbolName: String {
        switch self {
        case .compact: return "circle.circle"
        case .balanced: return "circle.dashed"
        case .spacious: return "circle"
        }
    }

    private var values: (iconSize: Double, itemSpacing: Double, ringSpacing: Double) {
        switch self {
        case .compact: return (40, 8, 10)
        case .balanced: return (48, 14, 18)
        case .spacious: return (60, 20, 28)
        }
    }

    public func apply(to appearance: inout AppearanceConfiguration) {
        appearance.iconSize = values.iconSize
        appearance.minimumItemSpacing = values.itemSpacing
        appearance.ringSpacing = values.ringSpacing
    }

    public func matches(_ appearance: AppearanceConfiguration) -> Bool {
        appearance.iconSize == values.iconSize
            && appearance.minimumItemSpacing == values.itemSpacing
            && appearance.ringSpacing == values.ringSpacing
    }
}
