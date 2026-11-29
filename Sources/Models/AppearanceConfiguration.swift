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

public struct BehaviorConfiguration: Codable, Equatable, Hashable, Sendable {
    public var openingPosition: OpeningPosition
    public var resetToRootOnDismiss: Bool
    public var showTooltips: Bool

    public static let `default` = BehaviorConfiguration(
        openingPosition: .cursor,
        resetToRootOnDismiss: true,
        showTooltips: true
    )

    public init(
        openingPosition: OpeningPosition = .cursor,
        resetToRootOnDismiss: Bool = true,
        showTooltips: Bool = true
    ) {
        self.openingPosition = openingPosition
        self.resetToRootOnDismiss = resetToRootOnDismiss
        self.showTooltips = showTooltips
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

    public static let iconSizeRange: ClosedRange<Double> = 28...96
    public static let minimumItemSpacingRange: ClosedRange<Double> = 4...48
    public static let ringSpacingRange: ClosedRange<Double> = 6...72
    public static let startingAngleRange: ClosedRange<Double> = -360...360
    public static let opacityRange: ClosedRange<Double> = 0.35...1.0
    public static let hoverScaleRange: ClosedRange<Double> = 1.0...1.20

    public static let `default` = AppearanceConfiguration(
        iconSize: 48,
        minimumItemSpacing: 14,
        ringSpacing: 18,
        startingAngleDegrees: 0,
        opacity: 0.92,
        theme: .adaptive,
        animationsEnabled: true,
        reduceMotion: false,
        hoverScale: 1.10
    )

    public init(
        iconSize: Double = 48,
        minimumItemSpacing: Double = 14,
        ringSpacing: Double = 18,
        startingAngleDegrees: Double = 0,
        opacity: Double = 0.92,
        theme: ThemeMode = .adaptive,
        animationsEnabled: Bool = true,
        reduceMotion: Bool = false,
        hoverScale: Double = 1.10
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
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = AppearanceConfiguration.default
        self.iconSize = try c.decodeIfPresent(Double.self, forKey: .iconSize) ?? d.iconSize
        self.minimumItemSpacing = try c.decodeIfPresent(Double.self, forKey: .minimumItemSpacing) ?? d.minimumItemSpacing
        self.ringSpacing = try c.decodeIfPresent(Double.self, forKey: .ringSpacing) ?? d.ringSpacing
        self.startingAngleDegrees = try c.decodeIfPresent(Double.self, forKey: .startingAngleDegrees) ?? d.startingAngleDegrees
        self.opacity = try c.decodeIfPresent(Double.self, forKey: .opacity) ?? d.opacity
        self.theme = try c.decodeIfPresent(ThemeMode.self, forKey: .theme) ?? d.theme
        self.animationsEnabled = try c.decodeIfPresent(Bool.self, forKey: .animationsEnabled) ?? d.animationsEnabled
        self.reduceMotion = try c.decodeIfPresent(Bool.self, forKey: .reduceMotion) ?? d.reduceMotion
        self.hoverScale = try c.decodeIfPresent(Double.self, forKey: .hoverScale) ?? d.hoverScale
    }
}
