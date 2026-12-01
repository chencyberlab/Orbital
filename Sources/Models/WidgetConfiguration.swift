import CoreGraphics
import Foundation

/// Built-in live macOS telemetry and quick-control widgets that can be attached beside the main Orbital ring.
public enum WidgetKind: String, Codable, CaseIterable, Identifiable, Hashable, Sendable {
    case battery
    case system
    case storage
    case network
    case cpu
    case memory
    case audio
    case clock
    case uptime
    case quickControls

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .battery: return "Battery"
        case .system: return "System (CPU & RAM)"
        case .storage: return "Storage"
        case .network: return "Network Speed"
        case .cpu: return "CPU & Load"
        case .memory: return "Memory"
        case .audio: return "Sound"
        case .clock: return "Clock & Date"
        case .uptime: return "System Status"
        case .quickControls: return "Quick Bar"
        }
    }

    public var description: String {
        switch self {
        case .battery:
            return "Charge level, charging status, time remaining, and Low Power Mode."
        case .system:
            return "Combined live CPU and RAM usage with an activity bar meter."
        case .storage:
            return "Available and total capacity of your startup disk with a usage bar."
        case .network:
            return "Live download and upload speed with active Wi-Fi or Ethernet status."
        case .cpu:
            return "Dedicated processor utilization, active cores, and 1-minute load average."
        case .memory:
            return "Detailed RAM usage, total installed memory, and pressure bar."
        case .audio:
            return "Current output device, live volume bar, and one-click mute toggle."
        case .clock:
            return "Current local time and calendar date at a glance."
        case .uptime:
            return "Mac uptime, thermal state, Low Power Mode, and running apps count."
        case .quickControls:
            return "Quick mute toggle and shortcuts to Displays, Network, Bluetooth, and Widget settings."
        }
    }

    public var symbolName: String {
        switch self {
        case .battery: return "battery.75percent"
        case .system: return "cpu"
        case .storage: return "internaldrive"
        case .network: return "network"
        case .cpu: return "gauge.with.dots.needle.67percent"
        case .memory: return "memorychip"
        case .audio: return "speaker.wave.2"
        case .clock: return "clock"
        case .uptime: return "bolt.heart"
        case .quickControls: return "switch.2"
        }
    }

    /// Preferred row height in points inside the side widget panel.
    public var rowHeight: CGFloat {
        switch self {
        case .battery: return 44
        case .system: return 44
        case .storage: return 54
        case .network: return 44
        case .cpu: return 44
        case .memory: return 54
        case .audio: return 54
        case .clock: return 44
        case .uptime: return 44
        case .quickControls: return 36
        }
    }
}

/// Which side of the radial ring the widget panel appears on.
public enum WidgetPlacement: String, Codable, CaseIterable, Identifiable, Hashable, Sendable {
    /// Places the panel to the right of the ring, flipping smoothly to the left near the right display edge.
    case auto
    case right
    case left

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .auto: return "Auto (Prefer Right)"
        case .right: return "Right of Ring"
        case .left: return "Left of Ring"
        }
    }
}

/// Visual attachment style between the main radial ring and the side widget panel.
public enum WidgetPanelStyle: String, Codable, CaseIterable, Identifiable, Hashable, Sendable {
    /// Panel fused to the ring: its straight top and bottom edges run directly into the circle.
    case connected
    /// Panel that curves around the ring with an even, see-through gap between them (like the ring's centre hole).
    case orbiting
    /// Separate matching glass/solid card floating beside the ring.
    case floating

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .connected: return "Connected Wing"
        case .orbiting: return "Orbiting Wing"
        case .floating: return "Floating Card"
        }
    }
}

/// Width preset for the side widget panel.
public enum WidgetPanelWidth: String, Codable, CaseIterable, Identifiable, Hashable, Sendable {
    case compact
    case standard
    case wide

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .compact: return "Compact"
        case .standard: return "Standard"
        case .wide: return "Wide"
        }
    }

    public var pointWidth: CGFloat {
        switch self {
        case .compact: return 226
        case .standard: return 254
        case .wide: return 288
        }
    }
}

/// A single configured widget slot inside the side panel.
public struct WidgetItem: Identifiable, Codable, Equatable, Hashable, Sendable {
    public var id: UUID
    public var kind: WidgetKind

    public init(id: UUID = UUID(), kind: WidgetKind) {
        self.id = id
        self.kind = kind
    }
}

/// Optional side widget panel settings stored alongside Orbital's configuration.
public struct WidgetConfiguration: Codable, Equatable, Hashable, Sendable {
    public static let maxWidgetCount = 8

    /// Deterministic default widget set (Battery, System CPU/RAM, Storage, Quick Bar).
    public static let starterItems: [WidgetItem] = [
        WidgetItem(id: UUID(uuidString: "A1000001-0000-4000-8000-000000000001")!, kind: .battery),
        WidgetItem(id: UUID(uuidString: "A1000002-0000-4000-8000-000000000002")!, kind: .system),
        WidgetItem(id: UUID(uuidString: "A1000003-0000-4000-8000-000000000003")!, kind: .storage),
        WidgetItem(id: UUID(uuidString: "A1000004-0000-4000-8000-000000000004")!, kind: .quickControls)
    ]

    public var enabled: Bool
    public var placement: WidgetPlacement
    public var style: WidgetPanelStyle
    public var panelWidth: WidgetPanelWidth
    public var items: [WidgetItem]

    public static let `default` = WidgetConfiguration()

    public init(
        enabled: Bool = false,
        placement: WidgetPlacement = .auto,
        style: WidgetPanelStyle = .connected,
        panelWidth: WidgetPanelWidth = .standard,
        items: [WidgetItem] = WidgetConfiguration.starterItems
    ) {
        self.enabled = enabled
        self.placement = placement
        self.style = style
        self.panelWidth = panelWidth
        self.items = items
    }

    /// True only when the feature is turned on and at least one widget is configured.
    public var isEffectivelyVisible: Bool {
        enabled && !items.isEmpty
    }

    enum CodingKeys: String, CodingKey {
        case enabled
        case placement
        case style
        case panelWidth
        case items
    }

    /// Lenient decoding: missing or future-version widget options and unknown widget kinds
    /// fall back gracefully instead of causing older builds to treat config.json as corrupted.
    /// Retired keys (e.g. the former `showAccentGlow`) are simply ignored.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = WidgetConfiguration.default
        self.enabled = (try? c.decodeIfPresent(Bool.self, forKey: .enabled)) ?? d.enabled
        self.placement = (try? c.decodeIfPresent(WidgetPlacement.self, forKey: .placement)) ?? d.placement
        self.style = (try? c.decodeIfPresent(WidgetPanelStyle.self, forKey: .style)) ?? d.style
        self.panelWidth = (try? c.decodeIfPresent(WidgetPanelWidth.self, forKey: .panelWidth)) ?? d.panelWidth

        if c.contains(.items) {
            if var unkeyed = try? c.nestedUnkeyedContainer(forKey: .items) {
                var decoded: [WidgetItem] = []
                while !unkeyed.isAtEnd {
                    if let raw = try? unkeyed.decode(RawWidgetItem.self) {
                        if let kind = WidgetKind(rawValue: raw.kind) {
                            decoded.append(WidgetItem(id: raw.id ?? UUID(), kind: kind))
                        }
                    } else {
                        _ = try? unkeyed.decode(IgnoredJSONValue.self)
                    }
                }
                self.items = decoded
            } else {
                self.items = d.items
            }
        } else {
            self.items = d.items
        }
    }
}

private struct RawWidgetItem: Decodable {
    let id: UUID?
    let kind: String
}

private struct IgnoredJSONValue: Decodable {
    init(from decoder: Decoder) throws {
        // Consume any unknown element cleanly.
    }
}
