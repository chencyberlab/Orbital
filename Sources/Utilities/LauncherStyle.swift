import AppKit
import SwiftUI

extension LauncherAccent {
    /// AppKit colour for the launcher. `.system` resolves the user's macOS accent colour at render time.
    public var nsColor: NSColor {
        switch self {
        case .system: return .controlAccentColor
        case .blue: return .systemBlue
        case .purple: return .systemPurple
        case .pink: return .systemPink
        case .red: return .systemRed
        case .orange: return .systemOrange
        case .yellow: return .systemYellow
        case .green: return .systemGreen
        case .graphite: return .systemGray
        }
    }

    public var swiftUIColor: Color {
        Color(nsColor: nsColor)
    }
}

/// Shared colour decisions for the launcher disc so the live preview and the real launcher stay in sync.
public enum LauncherPalette {
    /// Fill behind a hovered item.
    public static func hoverFill(accent: NSColor, isDark: Bool) -> NSColor {
        accent.withAlphaComponent(isDark ? 0.30 : 0.20)
    }

    /// Thin rim around a hovered item.
    public static func hoverBorder(accent: NSColor, isDark: Bool) -> NSColor {
        accent.withAlphaComponent(isDark ? 0.65 : 0.50)
    }

    /// Keyboard focus ring (stronger than hover so keyboard users can always find the selection).
    public static func focusRing(accent: NSColor) -> NSColor {
        accent.withAlphaComponent(0.95)
    }

    /// Accent wash laid over the glass material for the Tinted backdrop style.
    public static func tintOverlay(accent: NSColor, isDark: Bool) -> NSColor {
        accent.withAlphaComponent(isDark ? 0.22 : 0.16)
    }

    /// Opaque surface for the Solid backdrop style and Reduce Transparency.
    public static func solidSurface(isDark: Bool) -> NSColor {
        isDark ? NSColor(white: 0.14, alpha: 1.0) : NSColor(white: 0.96, alpha: 1.0)
    }
}
