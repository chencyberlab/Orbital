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

public enum OrbitalItemKind: Equatable, Hashable, Sendable {
    case application(ApplicationReference)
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

    public static func folder(
        id: UUID = UUID(),
        page: OrbitalPage
    ) -> OrbitalItem {
        OrbitalItem(id: id, kind: .folder(page))
    }

    public var displayName: String {
        switch kind {
        case .application(let app): return app.name
        case .folder(let page): return page.name
        }
    }

    public var isFolder: Bool {
        if case .folder = kind { return true }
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
}

extension OrbitalItem: Codable {
    private enum CodingKeys: String, CodingKey {
        case id
        case type
        case name
        case bundleIdentifier
        case path
        case page
    }

    private enum ItemType: String, Codable {
        case application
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
                case .application:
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

    /// Custom folder icon filenames referenced by this page and every nested folder.
    public var referencedCustomIconFilenames: Set<String> {
        var result = Set<String>()
        if let customIconFilename {
            result.insert(customIconFilename)
        }
        for ring in rings {
            for item in ring.items {
                if case .folder(let child) = item.kind {
                    result.formUnion(child.referencedCustomIconFilenames)
                }
            }
        }
        return result
    }
}

public struct OrbitalConfiguration: Codable, Equatable, Hashable, Sendable {
    public static let currentSchemaVersion = 1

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
}
