import Foundation

public struct ApplicationReference: Codable, Equatable, Hashable, Sendable {
    public var name: String
    public var bundleIdentifier: String?
    public var path: String

    public init(name: String, bundleIdentifier: String?, path: String) {
        self.name = name
        self.bundleIdentifier = bundleIdentifier
        self.path = path
    }
}

public enum ShortcutTargetKind: String, Codable, CaseIterable, Hashable, Sendable {
    case url
    case filePath

    public var displayName: String {
        switch self {
        case .url: return "Website / URL"
        case .filePath: return "File or Folder"
        }
    }
}

public struct ShortcutReference: Codable, Equatable, Hashable, Sendable {
    public var name: String
    public var targetKind: ShortcutTargetKind
    public var target: String
    public var symbolName: String?
    public var customIconFilename: String?
    public var badgeAccent: LauncherAccent?

    public init(
        name: String,
        targetKind: ShortcutTargetKind,
        target: String,
        symbolName: String? = nil,
        customIconFilename: String? = nil,
        badgeAccent: LauncherAccent? = nil
    ) {
        self.name = name
        self.targetKind = targetKind
        self.target = target
        self.symbolName = symbolName
        self.customIconFilename = customIconFilename
        self.badgeAccent = badgeAccent
    }

    enum CodingKeys: String, CodingKey {
        case name
        case targetKind
        case target
        case symbolName
        case customIconFilename
        case badgeAccent
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.name = try c.decode(String.self, forKey: .name)
        self.targetKind = try c.decode(ShortcutTargetKind.self, forKey: .targetKind)
        self.target = try c.decode(String.self, forKey: .target)
        self.symbolName = try c.decodeIfPresent(String.self, forKey: .symbolName)
        self.customIconFilename = try c.decodeIfPresent(String.self, forKey: .customIconFilename)
        self.badgeAccent = try? c.decodeIfPresent(LauncherAccent.self, forKey: .badgeAccent)
    }

    /// True when the shortcut points to an HTTP or HTTPS website with a host.
    public var isWebURL: Bool {
        guard targetKind == .url,
              let url = URL(string: target),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = url.host, !host.isEmpty else {
            return false
        }
        return true
    }

    /// Concise human-readable destination shown in tooltips and Settings rows.
    public var displayDestination: String {
        switch targetKind {
        case .url:
            if let url = URL(string: target),
               let scheme = url.scheme?.lowercased(),
               (scheme == "http" || scheme == "https"),
               let rawHost = url.host, !rawHost.isEmpty {
                let host = rawHost.lowercased().hasPrefix("www.") ? String(rawHost.dropFirst(4)) : rawHost
                let trimmedPath = url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                if trimmedPath.isEmpty {
                    return host
                }
                return "\(host)/\(trimmedPath)"
            }
            return target
        case .filePath:
            return (target as NSString).abbreviatingWithTildeInPath
        }
    }

    /// `displayDestination` shortened for compact UI such as launcher tooltips and VoiceOver labels: long
    /// destinations keep their start (the site or folder) and their end (the page or file), joined by "…".
    public func compactDestination(maxLength: Int = 44) -> String {
        let full = displayDestination
        guard maxLength >= 8, full.count > maxLength else { return full }
        let available = maxLength - 1
        let head = (available * 3) / 5
        let tail = available - head
        return String(full.prefix(head)) + "…" + String(full.suffix(tail))
    }

    /// Secondary searchable text (host/path) so typing a site domain finds the shortcut even under a custom alias.
    public var searchDestination: String {
        switch targetKind {
        case .url:
            if let url = URL(string: target), let host = url.host, !host.isEmpty {
                return host.lowercased().hasPrefix("www.") ? String(host.dropFirst(4)) : host
            }
            return target
        case .filePath:
            // NSString path API: `URL(fileURLWithPath:)` would stat the path (slow on a network share) on every keystroke.
            return (target as NSString).lastPathComponent
        }
    }
}

public enum OrbitalItemKind: Equatable, Hashable, Sendable {
    case application(ApplicationReference)
    case shortcut(ShortcutReference)
    case folder(OrbitalPage)
}

public struct OrbitalItem: Identifiable, Equatable, Hashable, Sendable {
    public var id: UUID
    public var kind: OrbitalItemKind

    public init(id: UUID = UUID(), kind: OrbitalItemKind) {
        self.id = id
        self.kind = kind
    }

    public static func application(
        id: UUID = UUID(),
        name: String,
        bundleIdentifier: String?,
        path: String
    ) -> OrbitalItem {
        OrbitalItem(
            id: id,
            kind: .application(ApplicationReference(name: name, bundleIdentifier: bundleIdentifier, path: path))
        )
    }

    public static func shortcut(
        id: UUID = UUID(),
        name: String,
        targetKind: ShortcutTargetKind,
        target: String,
        symbolName: String? = nil,
        customIconFilename: String? = nil,
        badgeAccent: LauncherAccent? = nil
    ) -> OrbitalItem {
        OrbitalItem(
            id: id,
            kind: .shortcut(ShortcutReference(
                name: name,
                targetKind: targetKind,
                target: target,
                symbolName: symbolName,
                customIconFilename: customIconFilename,
                badgeAccent: badgeAccent
            ))
        )
    }

    public static func shortcut(
        id: UUID = UUID(),
        _ reference: ShortcutReference
    ) -> OrbitalItem {
        OrbitalItem(id: id, kind: .shortcut(reference))
    }

    public static func folder(
        id: UUID = UUID(),
        page: OrbitalPage
    ) -> OrbitalItem {
        OrbitalItem(id: id, kind: .folder(page))
    }

    public var displayName: String {
        switch kind {
        case .application(let app): return app.name
        case .shortcut(let shortcut): return shortcut.name
        case .folder(let page): return page.name
        }
    }

    public var isFolder: Bool {
        if case .folder = kind { return true }
        return false
    }

    public var isShortcut: Bool {
        if case .shortcut = kind { return true }
        return false
    }

    public var folderPage: OrbitalPage? {
        if case .folder(let page) = kind { return page }
        return nil
    }

    public var applicationReference: ApplicationReference? {
        if case .application(let app) = kind { return app }
        return nil
    }

    public var shortcutReference: ShortcutReference? {
        if case .shortcut(let shortcut) = kind { return shortcut }
        return nil
    }
}

extension OrbitalItem: Codable {
    private enum CodingKeys: String, CodingKey {
        case id
        case type
        case name
        case bundleIdentifier
        case path
        case targetKind
        case target
        case symbolName
        case customIconFilename
        case badgeAccent
        case page
    }

    private enum ItemType: String, Codable {
        case application
        case shortcut
        case folder
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decode(UUID.self, forKey: .id)
        let type = try c.decode(ItemType.self, forKey: .type)
        switch type {
        case .application:
            let name = try c.decode(String.self, forKey: .name)
            let bundleIdentifier = try c.decodeIfPresent(String.self, forKey: .bundleIdentifier)
            let path = try c.decode(String.self, forKey: .path)
            self.kind = .application(ApplicationReference(name: name, bundleIdentifier: bundleIdentifier, path: path))
        case .shortcut:
            let name = try c.decode(String.self, forKey: .name)
            let targetKind = try c.decode(ShortcutTargetKind.self, forKey: .targetKind)
            let target = try c.decode(String.self, forKey: .target)
            let symbolName = try c.decodeIfPresent(String.self, forKey: .symbolName)
            let customIconFilename = try c.decodeIfPresent(String.self, forKey: .customIconFilename)
            let badgeAccent = try? c.decodeIfPresent(LauncherAccent.self, forKey: .badgeAccent)
            self.kind = .shortcut(ShortcutReference(
                name: name,
                targetKind: targetKind,
                target: target,
                symbolName: symbolName,
                customIconFilename: customIconFilename,
                badgeAccent: badgeAccent
            ))
        case .folder:
            let page = try c.decode(OrbitalPage.self, forKey: .page)
            self.kind = .folder(page)
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        switch kind {
        case .application(let app):
            try c.encode(ItemType.application, forKey: .type)
            try c.encode(app.name, forKey: .name)
            try c.encodeIfPresent(app.bundleIdentifier, forKey: .bundleIdentifier)
            try c.encode(app.path, forKey: .path)
        case .shortcut(let shortcut):
            try c.encode(ItemType.shortcut, forKey: .type)
            try c.encode(shortcut.name, forKey: .name)
            try c.encode(shortcut.targetKind, forKey: .targetKind)
            try c.encode(shortcut.target, forKey: .target)
            try c.encodeIfPresent(shortcut.symbolName, forKey: .symbolName)
            try c.encodeIfPresent(shortcut.customIconFilename, forKey: .customIconFilename)
            try c.encodeIfPresent(shortcut.badgeAccent, forKey: .badgeAccent)
        case .folder(let page):
            try c.encode(ItemType.folder, forKey: .type)
            try c.encode(page, forKey: .page)
        }
    }
}

public struct OrbitalRing: Identifiable, Codable, Equatable, Hashable, Sendable {
    public var id: UUID
    public var name: String
    public var items: [OrbitalItem]
    public var iconSizeOverride: Double?
    public var radiusOverride: Double?
    public var minimumItemSpacingOverride: Double?
    public var startingAngleDegreesOverride: Double?

    public init(
        id: UUID = UUID(),
        name: String,
        items: [OrbitalItem] = [],
        iconSizeOverride: Double? = nil,
        radiusOverride: Double? = nil,
        minimumItemSpacingOverride: Double? = nil,
        startingAngleDegreesOverride: Double? = nil
    ) {
        self.id = id
        self.name = name
        self.items = items
        self.iconSizeOverride = iconSizeOverride
        self.radiusOverride = radiusOverride
        self.minimumItemSpacingOverride = minimumItemSpacingOverride
        self.startingAngleDegreesOverride = startingAngleDegreesOverride
    }
}

public struct OrbitalPage: Identifiable, Codable, Equatable, Hashable, Sendable {
    public var id: UUID
    public var name: String
    public var rings: [OrbitalRing]
    public var customIconFilename: String?
    public var symbolName: String?

    public init(
        id: UUID = UUID(),
        name: String,
        rings: [OrbitalRing] = [OrbitalRing(name: "Inner Ring")],
        customIconFilename: String? = nil,
        symbolName: String? = nil
    ) {
        self.id = id
        self.name = name
        self.rings = rings
        self.customIconFilename = customIconFilename
        self.symbolName = symbolName
    }

    public var totalItemCount: Int {
        rings.reduce(0) { partial, ring in
            partial + ring.items.reduce(0) { itemSum, item in
                switch item.kind {
                case .application, .shortcut:
                    return itemSum + 1
                case .folder(let child):
                    return itemSum + 1 + child.totalItemCount
                }
            }
        }
    }

    public var directItemCount: Int {
        rings.reduce(0) { $0 + $1.items.count }
    }

    public var isEmpty: Bool {
        directItemCount == 0
    }

    /// True when this page or any nested folder contains a shortcut.
    public var containsShortcuts: Bool {
        rings.contains { ring in
            ring.items.contains { item in
                switch item.kind {
                case .shortcut: return true
                case .application: return false
                case .folder(let child): return child.containsShortcuts
                }
            }
        }
    }

    /// Replaces custom icon filenames (on this page, its shortcuts, and nested folders) according to `map`.
    public mutating func remapCustomIconFilenames(_ map: [String: String]) {
        guard !map.isEmpty else { return }
        if let filename = customIconFilename, let replacement = map[filename] {
            customIconFilename = replacement
        }
        for rIdx in rings.indices {
            for iIdx in rings[rIdx].items.indices {
                switch rings[rIdx].items[iIdx].kind {
                case .application:
                    break
                case .shortcut(var shortcut):
                    if let filename = shortcut.customIconFilename, let replacement = map[filename] {
                        shortcut.customIconFilename = replacement
                        rings[rIdx].items[iIdx].kind = .shortcut(shortcut)
                    }
                case .folder(var child):
                    child.remapCustomIconFilenames(map)
                    rings[rIdx].items[iIdx].kind = .folder(child)
                }
            }
        }
    }

    /// Custom icon filenames referenced by this page, its shortcuts, and every nested folder.
    public var referencedCustomIconFilenames: Set<String> {
        var result = Set<String>()
        if let customIconFilename {
            result.insert(customIconFilename)
        }
        for ring in rings {
            for item in ring.items {
                switch item.kind {
                case .application:
                    break
                case .shortcut(let shortcut):
                    if let filename = shortcut.customIconFilename {
                        result.insert(filename)
                    }
                case .folder(let child):
                    result.formUnion(child.referencedCustomIconFilenames)
                }
            }
        }
        return result
    }
}

public struct OrbitalConfiguration: Codable, Equatable, Hashable, Sendable {
    /// Newest configuration format this build reads and writes. History:
    /// - 1: applications, folders, rings, appearance, widgets (Orbital 0.1.0)
    /// - 2: web/URL/file shortcuts (Orbital 0.1.1)
    /// Whenever a feature needs a newer reader, bump this and extend `minimumReaderSchemaVersion`.
    public static let currentSchemaVersion = 2

    public var schemaVersion: Int
    public var hotkey: HotkeyConfiguration
    public var behavior: BehaviorConfiguration
    public var appearance: AppearanceConfiguration
    public var widgets: WidgetConfiguration
    public var root: OrbitalPage

    public init(
        schemaVersion: Int = OrbitalConfiguration.currentSchemaVersion,
        hotkey: HotkeyConfiguration = .defaultHotkey,
        behavior: BehaviorConfiguration = .default,
        appearance: AppearanceConfiguration = .default,
        widgets: WidgetConfiguration = .default,
        root: OrbitalPage = OrbitalPage(name: "Root", rings: [OrbitalRing(name: "Inner Ring")])
    ) {
        self.schemaVersion = schemaVersion
        self.hotkey = hotkey
        self.behavior = behavior
        self.appearance = appearance
        self.widgets = widgets
        self.root = root
    }

    enum CodingKeys: String, CodingKey {
        case schemaVersion
        case hotkey
        case behavior
        case appearance
        case widgets
        case root
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.schemaVersion = try c.decode(Int.self, forKey: .schemaVersion)
        self.hotkey = try c.decodeIfPresent(HotkeyConfiguration.self, forKey: .hotkey) ?? .defaultHotkey
        self.behavior = try c.decodeIfPresent(BehaviorConfiguration.self, forKey: .behavior) ?? .default
        self.appearance = try c.decodeIfPresent(AppearanceConfiguration.self, forKey: .appearance) ?? .default
        self.widgets = (try? c.decodeIfPresent(WidgetConfiguration.self, forKey: .widgets)) ?? .default
        self.root = try c.decode(OrbitalPage.self, forKey: .root)
    }

    /// Oldest schema whose readers understand everything in this configuration. Files are written with it, so a
    /// configuration that uses no newer features stays readable by older Orbital builds (0.1.0 reads schema 1).
    public var minimumReaderSchemaVersion: Int {
        root.containsShortcuts ? 2 : 1
    }
}
