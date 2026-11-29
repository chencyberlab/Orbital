import AppKit

@MainActor
public enum AccessibilitySupport {
    public static var systemReduceMotion: Bool {
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }

    public static var systemReduceTransparency: Bool {
        NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
    }

    public static func effectiveMotionStyle(for appearance: AppearanceConfiguration) -> MotionStyle {
        if !appearance.animationsEnabled {
            return .disabled
        }
        if appearance.reduceMotion || systemReduceMotion {
            return .reduced
        }
        return .full
    }
}

public enum MotionStyle: Equatable, Sendable {
    case full
    case reduced
    case disabled
}
