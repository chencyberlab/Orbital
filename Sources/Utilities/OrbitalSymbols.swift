import AppKit
import CoreGraphics

public struct FolderIconPreset: Identifiable, Equatable, Hashable, Sendable {
    public var id: String { symbolName }
    public let symbolName: String
    public let label: String
    public let keywords: String

    public init(symbolName: String, label: String, keywords: String = "") {
        self.symbolName = symbolName
        self.label = label
        self.keywords = keywords
    }
}

public struct FolderIconCategory: Identifiable, Equatable, Sendable {
    public var id: String { title }
    public let title: String
    public let topColor: (CGFloat, CGFloat, CGFloat)
    public let bottomColor: (CGFloat, CGFloat, CGFloat)
    public let presets: [FolderIconPreset]

    public static func == (lhs: FolderIconCategory, rhs: FolderIconCategory) -> Bool {
        lhs.title == rhs.title && lhs.presets == rhs.presets
    }
}

public enum OrbitalSymbols {
    /// Curated library of native macOS SF Symbol folder and shortcut icons organized by app category,
    /// each paired with a restrained category gradient so folders are visually distinct in the ring.
    public static let folderIconCategories: [FolderIconCategory] = [
        FolderIconCategory(
            title: "General",
            topColor: (0.24, 0.52, 0.94),
            bottomColor: (0.14, 0.34, 0.72),
            presets: [
                FolderIconPreset(symbolName: "folder.fill", label: "Folder", keywords: "general default directory"),
                FolderIconPreset(symbolName: "star.fill", label: "Favorites", keywords: "starred top pinned best"),
                FolderIconPreset(symbolName: "sparkles", label: "AI & Assistants", keywords: "ai llm chatgpt claude gemini magic"),
                FolderIconPreset(symbolName: "tray.full.fill", label: "Inbox & Archive", keywords: "inbox archive box"),
                FolderIconPreset(symbolName: "bookmark.fill", label: "Bookmarks", keywords: "saved links"),
                FolderIconPreset(symbolName: "pin.fill", label: "Pinned", keywords: "quick daily")
            ]
        ),
        FolderIconCategory(
            title: "Development",
            topColor: (0.35, 0.39, 0.90),
            bottomColor: (0.21, 0.24, 0.66),
            presets: [
                FolderIconPreset(symbolName: "terminal.fill", label: "Terminal & CLI", keywords: "shell bash zsh console"),
                FolderIconPreset(symbolName: "chevron.left.forwardslash.chevron.right", label: "Code & IDEs", keywords: "programming editor xcode vscode"),
                FolderIconPreset(symbolName: "hammer.fill", label: "Build & Dev Tools", keywords: "compile tools sdk"),
                FolderIconPreset(symbolName: "cpu.fill", label: "Systems & Hardware", keywords: "chip kernel lowlevel"),
                FolderIconPreset(symbolName: "server.rack", label: "Servers & DevOps", keywords: "docker kubernetes cloud infra"),
                FolderIconPreset(symbolName: "cylinder.split.1x2.fill", label: "Databases", keywords: "sql postgres sqlite data"),
                FolderIconPreset(symbolName: "network", label: "Networking", keywords: "api proxy vpn http")
            ]
        ),
        FolderIconCategory(
            title: "Social & Communication",
            topColor: (0.14, 0.66, 0.80),
            bottomColor: (0.09, 0.44, 0.60),
            presets: [
                FolderIconPreset(symbolName: "bubble.left.and.bubble.right.fill", label: "Social & Chat", keywords: "social network discord slack x twitter"),
                FolderIconPreset(symbolName: "message.fill", label: "Messaging", keywords: "imessage whatsapp telegram signal"),
                FolderIconPreset(symbolName: "envelope.fill", label: "Email", keywords: "mail inbox newsletter"),
                FolderIconPreset(symbolName: "video.fill", label: "Video Calls", keywords: "zoom meet facetime teams"),
                FolderIconPreset(symbolName: "person.2.fill", label: "Contacts & Teams", keywords: "people community social"),
                FolderIconPreset(symbolName: "megaphone.fill", label: "Feeds & News", keywords: "rss news social announcements")
            ]
        ),
        FolderIconCategory(
            title: "Video, Audio & Media",
            topColor: (0.90, 0.34, 0.42),
            bottomColor: (0.68, 0.19, 0.28),
            presets: [
                FolderIconPreset(symbolName: "play.rectangle.fill", label: "Video & Streaming", keywords: "youtube netflix tv player"),
                FolderIconPreset(symbolName: "film.fill", label: "Video Editing", keywords: "movies cinema final cut premiere davinci"),
                FolderIconPreset(symbolName: "camera.fill", label: "Photography", keywords: "camera lightroom raw"),
                FolderIconPreset(symbolName: "photo.fill", label: "Photos & Gallery", keywords: "images pictures"),
                FolderIconPreset(symbolName: "music.note", label: "Music", keywords: "spotify apple music audio"),
                FolderIconPreset(symbolName: "headphones", label: "Podcasts & Listening", keywords: "audio podcast"),
                FolderIconPreset(symbolName: "waveform", label: "Audio Editing", keywords: "daw logic garageband sound")
            ]
        ),
        FolderIconCategory(
            title: "Design & Creative",
            topColor: (0.66, 0.36, 0.90),
            bottomColor: (0.45, 0.20, 0.68),
            presets: [
                FolderIconPreset(symbolName: "paintbrush.fill", label: "Design & Art", keywords: "figma sketch photoshop graphics"),
                FolderIconPreset(symbolName: "pencil.and.outline", label: "Drawing & Vector", keywords: "illustrator affinity draw"),
                FolderIconPreset(symbolName: "cube.fill", label: "3D & Modeling", keywords: "blender cinema4d cad"),
                FolderIconPreset(symbolName: "swatchpalette.fill", label: "Colors & UI", keywords: "palette theme ui ux")
            ]
        ),
        FolderIconCategory(
            title: "Productivity & Work",
            topColor: (0.20, 0.56, 0.92),
            bottomColor: (0.12, 0.36, 0.68),
            presets: [
                FolderIconPreset(symbolName: "doc.text.fill", label: "Documents & Writing", keywords: "word pages markdown writer"),
                FolderIconPreset(symbolName: "note.text", label: "Notes", keywords: "obsidian notion bear notes"),
                FolderIconPreset(symbolName: "calendar", label: "Calendar & Planning", keywords: "schedule events time"),
                FolderIconPreset(symbolName: "checklist", label: "Tasks & To-Do", keywords: "reminders things todoist"),
                FolderIconPreset(symbolName: "chart.bar.fill", label: "Analytics & Sheets", keywords: "excel numbers data finance"),
                FolderIconPreset(symbolName: "briefcase.fill", label: "Work & Office", keywords: "business office job")
            ]
        ),
        FolderIconCategory(
            title: "Finance & Markets",
            topColor: (0.90, 0.62, 0.16),
            bottomColor: (0.70, 0.42, 0.06),
            presets: [
                FolderIconPreset(symbolName: "creditcard.fill", label: "Finance & Banking", keywords: "money bank cards credit debit payments budget"),
                FolderIconPreset(symbolName: "building.columns.fill", label: "Banks", keywords: "bank savings accounts institution"),
                FolderIconPreset(symbolName: "chart.line.uptrend.xyaxis", label: "Stocks & Trading", keywords: "stocks shares equities trading market broker invest investing etf"),
                FolderIconPreset(symbolName: "bitcoinsign.circle.fill", label: "Crypto", keywords: "crypto bitcoin btc ethereum eth blockchain web3 defi exchange"),
                FolderIconPreset(symbolName: "wallet.bifold.fill", label: "Wallets", keywords: "wallet crypto hardware ledger metamask"),
                FolderIconPreset(symbolName: "chart.pie.fill", label: "Portfolio & Budget", keywords: "portfolio allocation budget spending net worth"),
                FolderIconPreset(symbolName: "dollarsign.circle.fill", label: "Money & Currency", keywords: "cash currency forex fx dollar euro exchange rates"),
                FolderIconPreset(symbolName: "banknote.fill", label: "Cash & Payments", keywords: "cash payments invoices bills transfers"),
                FolderIconPreset(symbolName: "percent", label: "Tax & Interest", keywords: "tax taxes interest rates loans mortgage")
            ]
        ),
        FolderIconCategory(
            title: "Web, Cloud & Reading",
            topColor: (0.18, 0.64, 0.68),
            bottomColor: (0.10, 0.43, 0.48),
            presets: [
                FolderIconPreset(symbolName: "globe", label: "Web & Browsers", keywords: "safari chrome firefox arc internet website url"),
                FolderIconPreset(symbolName: "link", label: "Link & Shortcut", keywords: "url website web bookmark shortcut"),
                FolderIconPreset(symbolName: "cloud.fill", label: "Cloud & Sync", keywords: "icloud dropbox drive backup"),
                FolderIconPreset(symbolName: "book.fill", label: "Reading & Reference", keywords: "books kindle pdf reader"),
                FolderIconPreset(symbolName: "books.vertical.fill", label: "Library & Study", keywords: "learning research education")
            ]
        ),
        FolderIconCategory(
            title: "Utilities & Security",
            topColor: (0.36, 0.46, 0.56),
            bottomColor: (0.22, 0.30, 0.38),
            presets: [
                FolderIconPreset(symbolName: "wrench.and.screwdriver.fill", label: "Utilities", keywords: "tools system maintenance"),
                FolderIconPreset(symbolName: "gearshape.fill", label: "System & Settings", keywords: "preferences config"),
                FolderIconPreset(symbolName: "lock.shield.fill", label: "Security & Passwords", keywords: "1password bitwarden vpn privacy"),
                FolderIconPreset(symbolName: "externaldrive.fill", label: "Storage & Disks", keywords: "files finder backup disk"),
                FolderIconPreset(symbolName: "bolt.fill", label: "Automation", keywords: "shortcuts scripts quick")
            ]
        ),
        FolderIconCategory(
            title: "Gaming & Lifestyle",
            topColor: (0.22, 0.68, 0.46),
            bottomColor: (0.12, 0.46, 0.30),
            presets: [
                FolderIconPreset(symbolName: "gamecontroller.fill", label: "Gaming", keywords: "games steam emulator play"),
                FolderIconPreset(symbolName: "cart.fill", label: "Shopping", keywords: "store ecommerce"),
                FolderIconPreset(symbolName: "map.fill", label: "Maps & Travel", keywords: "navigation flights travel"),
                FolderIconPreset(symbolName: "heart.fill", label: "Health & Lifestyle", keywords: "fitness wellness personal")
            ]
        )
    ]

    public static var allFolderIconPresets: [FolderIconPreset] {
        folderIconCategories.flatMap(\.presets)
    }

    /// Categories (and their presets) matching an icon-picker search: a category whose title matches keeps all of
    /// its icons; otherwise icons match by label, keywords, or symbol name. Empty categories are dropped.
    public static func filteredFolderIconCategories(matching query: String) -> [FolderIconCategory] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return folderIconCategories }
        return folderIconCategories.compactMap { category in
            let presets = category.title.localizedCaseInsensitiveContains(q)
                ? category.presets
                : category.presets.filter {
                    $0.label.localizedCaseInsensitiveContains(q)
                        || $0.keywords.localizedCaseInsensitiveContains(q)
                        || $0.symbolName.localizedCaseInsensitiveContains(q)
                }
            guard !presets.isEmpty else { return nil }
            return FolderIconCategory(
                title: category.title,
                topColor: category.topColor,
                bottomColor: category.bottomColor,
                presets: presets
            )
        }
    }

    public static func label(forSymbol symbolName: String?) -> String {
        let key = symbolName ?? "folder.fill"
        return allFolderIconPresets.first(where: { $0.symbolName == key })?.label ?? "Folder"
    }

    private static func gradientColors(forSymbol symbolName: String?) -> (top: CGColor, bottom: CGColor) {
        let key = symbolName ?? "folder.fill"
        if let category = folderIconCategories.first(where: { cat in
            cat.presets.contains(where: { $0.symbolName == key })
        }) {
            let t = category.topColor
            let b = category.bottomColor
            return (
                CGColor(red: t.0, green: t.1, blue: t.2, alpha: 0.94),
                CGColor(red: b.0, green: b.1, blue: b.2, alpha: 0.97)
            )
        }
        return (
            CGColor(red: 0.24, green: 0.52, blue: 0.94, alpha: 0.94),
            CGColor(red: 0.14, green: 0.34, blue: 0.72, alpha: 0.97)
        )
    }

    /// Draws a crisp, monochrome template status bar icon (18×18 pt) that adapts natively to light/dark menu bars.
    public static func makeStatusBarIcon() -> NSImage {
        let size = NSSize(width: 18, height: 18)
        let image = NSImage(size: size, flipped: false) { rect in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            ctx.setAllowsAntialiasing(true)
            ctx.setShouldAntialias(true)
            ctx.setStrokeColor(NSColor.black.cgColor)
            ctx.setFillColor(NSColor.black.cgColor)

            let center = CGPoint(x: rect.midX, y: rect.midY)

            // Outer ring
            ctx.setLineWidth(1.35)
            ctx.addArc(center: center, radius: 6.4, startAngle: 0, endAngle: .pi * 2, clockwise: false)
            ctx.strokePath()

            // Center dot
            let coreR: CGFloat = 2.0
            ctx.fillEllipse(in: CGRect(x: center.x - coreR, y: center.y - coreR, width: coreR * 2, height: coreR * 2))

            // 3 crisp satellite dots on outer ring
            let satR: CGFloat = 1.6
            for i in 0..<3 {
                let angle = CGFloat.pi * 0.5 + CGFloat(i) * (2.0 * .pi / 3.0)
                let p = CGPoint(x: center.x + 6.4 * cos(angle), y: center.y + 6.4 * sin(angle))
                ctx.fillEllipse(in: CGRect(x: p.x - satR, y: p.y - satR, width: satR * 2, height: satR * 2))
            }
            return true
        }
        image.isTemplate = true
        return image
    }

    @MainActor private static var bluetoothIcons: [CGFloat: NSImage] = [:]

    /// Shared Bluetooth template icon (cached per point size; it is drawn on demand at any backing scale).
    @MainActor
    public static func bluetoothTemplateIcon(pointSize: CGFloat = 15) -> NSImage {
        if let cached = bluetoothIcons[pointSize] {
            return cached
        }
        let image = makeBluetoothTemplateIcon(pointSize: pointSize)
        bluetoothIcons[pointSize] = image
        return image
    }

    /// Draws a crisp monochrome Bluetooth template icon matching SF Symbol stroke weight.
    public static func makeBluetoothTemplateIcon(pointSize: CGFloat = 15) -> NSImage {
        let size = NSSize(width: pointSize, height: pointSize)
        let image = NSImage(size: size, flipped: false) { rect in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            ctx.setAllowsAntialiasing(true)
            ctx.setShouldAntialias(true)
            ctx.setStrokeColor(NSColor.black.cgColor)
            ctx.setLineWidth(max(1.25, pointSize * 0.095))
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)

            let cx = rect.midX
            let cy = rect.midY
            let halfH = rect.height * 0.40
            let dx = rect.width * 0.27
            let qy = halfH * 0.50

            let path = CGMutablePath()
            // Upper-left tail -> center -> lower-right -> bottom -> top -> upper-right -> center -> lower-left tail
            path.move(to: CGPoint(x: cx - dx, y: cy + qy))
            path.addLine(to: CGPoint(x: cx + dx, y: cy - qy))
            path.addLine(to: CGPoint(x: cx, y: cy - halfH))
            path.addLine(to: CGPoint(x: cx, y: cy + halfH))
            path.addLine(to: CGPoint(x: cx + dx, y: cy + qy))
            path.addLine(to: CGPoint(x: cx - dx, y: cy - qy))

            ctx.addPath(path)
            ctx.strokePath()
            return true
        }
        image.isTemplate = true
        return image
    }

    /// Renders a visually distinct virtual folder icon (category-tinted circular orbital plate or custom image)
    /// so folders are immediately distinguishable from macOS application icons.
    public static func makeFolderIcon(
        page: OrbitalPage,
        customImage: NSImage?,
        targetSize: CGFloat = 96
    ) -> NSImage {
        let size = NSSize(width: targetSize, height: targetSize)
        let image = NSImage(size: size, flipped: false) { rect in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            ctx.setAllowsAntialiasing(true)
            ctx.setShouldAntialias(true)

            if let customImage, customImage.isValid {
                let inset = targetSize * 0.06
                let clipRect = rect.insetBy(dx: inset, dy: inset)
                ctx.saveGState()
                ctx.addEllipse(in: clipRect)
                ctx.clip()

                let imgSize = customImage.size
                let aspect = imgSize.width / max(1, imgSize.height)
                let drawRect: NSRect
                if aspect >= 1.0 {
                    let h = clipRect.width / aspect
                    drawRect = NSRect(x: clipRect.minX, y: clipRect.midY - h * 0.5, width: clipRect.width, height: h)
                } else {
                    let w = clipRect.height * aspect
                    drawRect = NSRect(x: clipRect.midX - w * 0.5, y: clipRect.minY, width: w, height: clipRect.height)
                }
                customImage.draw(in: drawRect, from: .zero, operation: .sourceOver, fraction: 1.0)
                ctx.restoreGState()

                ctx.setStrokeColor(NSColor.controlAccentColor.withAlphaComponent(0.9).cgColor)
                ctx.setLineWidth(max(2.0, targetSize * 0.032))
                ctx.addEllipse(in: clipRect.insetBy(dx: 1, dy: 1))
                ctx.strokePath()
                return true
            }

            let inset = targetSize * 0.06
            let plateRect = rect.insetBy(dx: inset, dy: inset)
            let cs = CGColorSpaceCreateDeviceRGB()
            let colors = gradientColors(forSymbol: page.symbolName)

            ctx.saveGState()
            ctx.addEllipse(in: plateRect)
            ctx.clip()
            if let grad = CGGradient(
                colorsSpace: cs,
                colors: [colors.top, colors.bottom] as CFArray,
                locations: [0.0, 1.0]
            ) {
                ctx.drawLinearGradient(
                    grad,
                    start: CGPoint(x: plateRect.midX, y: plateRect.maxY),
                    end: CGPoint(x: plateRect.midX, y: plateRect.minY),
                    options: []
                )
            }
            ctx.restoreGState()

            // Crisp ring border to signify orbital folder page
            ctx.setStrokeColor(CGColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 0.45))
            ctx.setLineWidth(max(1.5, targetSize * 0.025))
            ctx.addEllipse(in: plateRect.insetBy(dx: targetSize * 0.015, dy: targetSize * 0.015))
            ctx.strokePath()

            // Center SF Symbol
            let symName = page.symbolName ?? "folder.fill"
            let config = NSImage.SymbolConfiguration(pointSize: targetSize * 0.38, weight: .semibold)
            if let baseSym = NSImage(systemSymbolName: symName, accessibilityDescription: page.name)
                ?? NSImage(systemSymbolName: "folder.fill", accessibilityDescription: page.name),
               let configured = baseSym.withSymbolConfiguration(config) {
                let tinted = NSImage(size: configured.size, flipped: false) { sRect in
                    configured.draw(in: sRect)
                    NSColor.white.withAlphaComponent(0.96).set()
                    sRect.fill(using: .sourceAtop)
                    return true
                }
                let symSize = tinted.size
                let symRect = NSRect(
                    x: rect.midX - symSize.width * 0.5,
                    y: rect.midY - symSize.height * 0.5,
                    width: symSize.width,
                    height: symSize.height
                )
                tinted.draw(in: symRect, from: .zero, operation: .sourceOver, fraction: 1.0)
            }

            // Small bottom indicator dots when folder is non-empty
            let count = min(page.directItemCount, 3)
            if count > 0 {
                let dotR = max(2.0, targetSize * 0.030)
                let spacing = dotR * 2.8
                let totalW = CGFloat(count - 1) * spacing
                let startX = rect.midX - totalW * 0.5
                let dotY = plateRect.minY + targetSize * 0.13
                ctx.setFillColor(CGColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 0.85))
                for idx in 0..<count {
                    let x = startX + CGFloat(idx) * spacing
                    ctx.fillEllipse(in: CGRect(x: x - dotR, y: dotY - dotR, width: dotR * 2, height: dotR * 2))
                }
            }

            return true
        }
        return image
    }

    /// Renders a clear warning icon for missing/unavailable applications.
    public static func makeMissingAppIcon(targetSize: CGFloat = 96) -> NSImage {
        let size = NSSize(width: targetSize, height: targetSize)
        return NSImage(size: size, flipped: false) { rect in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            let inset = targetSize * 0.08
            let box = rect.insetBy(dx: inset, dy: inset)
            ctx.setFillColor(NSColor.systemGray.withAlphaComponent(0.35).cgColor)
            ctx.fillEllipse(in: box)
            ctx.setStrokeColor(NSColor.systemOrange.withAlphaComponent(0.85).cgColor)
            ctx.setLineWidth(max(2.0, targetSize * 0.03))
            ctx.setLineDash(phase: 0, lengths: [targetSize * 0.08, targetSize * 0.06])
            ctx.addEllipse(in: box)
            ctx.strokePath()

            let cfg = NSImage.SymbolConfiguration(pointSize: targetSize * 0.36, weight: .semibold)
            if let sym = NSImage(systemSymbolName: "questionmark.app.dashed", accessibilityDescription: "Missing application")?
                .withSymbolConfiguration(cfg) {
                let tinted = NSImage(size: sym.size, flipped: false) { r in
                    sym.draw(in: r)
                    NSColor.systemOrange.set()
                    r.fill(using: .sourceAtop)
                    return true
                }
                let drawRect = NSRect(
                    x: rect.midX - tinted.size.width * 0.5,
                    y: rect.midY - tinted.size.height * 0.5,
                    width: tinted.size.width,
                    height: tinted.size.height
                )
                tinted.draw(in: drawRect, from: .zero, operation: .sourceOver, fraction: 1.0)
            }
            return true
        }
    }

    // MARK: - Shortcut Icons

    private static let automaticShortcutGradients: [((CGFloat, CGFloat, CGFloat), (CGFloat, CGFloat, CGFloat))] = [
        ((0.22, 0.54, 0.96), (0.12, 0.34, 0.76)), // Blue
        ((0.16, 0.66, 0.72), (0.09, 0.44, 0.52)), // Teal
        ((0.40, 0.42, 0.92), (0.24, 0.26, 0.70)), // Indigo
        ((0.64, 0.36, 0.90), (0.44, 0.20, 0.68)), // Purple
        ((0.90, 0.34, 0.44), (0.68, 0.18, 0.28)), // Crimson
        ((0.94, 0.52, 0.20), (0.74, 0.34, 0.10)), // Orange
        ((0.20, 0.70, 0.46), (0.11, 0.48, 0.30)), // Emerald
        ((0.36, 0.46, 0.58), (0.22, 0.30, 0.40))  // Slate
    ]

    private static func shortcutGradientColors(for shortcut: ShortcutReference) -> (top: CGColor, bottom: CGColor) {
        if let accent = shortcut.badgeAccent {
            switch accent {
            case .system:
                let base = NSColor.controlAccentColor.usingColorSpace(.sRGB) ?? NSColor.systemBlue
                let top = base.blended(withFraction: 0.16, of: .white) ?? base
                let bottom = base.blended(withFraction: 0.28, of: .black) ?? base
                return (top.cgColor, bottom.cgColor)
            case .blue:
                return (CGColor(red: 0.22, green: 0.54, blue: 0.96, alpha: 0.96), CGColor(red: 0.12, green: 0.34, blue: 0.76, alpha: 0.98))
            case .purple:
                return (CGColor(red: 0.64, green: 0.36, blue: 0.90, alpha: 0.96), CGColor(red: 0.44, green: 0.20, blue: 0.68, alpha: 0.98))
            case .pink:
                return (CGColor(red: 0.94, green: 0.34, blue: 0.62, alpha: 0.96), CGColor(red: 0.72, green: 0.18, blue: 0.44, alpha: 0.98))
            case .red:
                return (CGColor(red: 0.92, green: 0.30, blue: 0.34, alpha: 0.96), CGColor(red: 0.70, green: 0.15, blue: 0.20, alpha: 0.98))
            case .orange:
                return (CGColor(red: 0.96, green: 0.54, blue: 0.20, alpha: 0.96), CGColor(red: 0.76, green: 0.34, blue: 0.10, alpha: 0.98))
            case .yellow:
                return (CGColor(red: 0.94, green: 0.74, blue: 0.18, alpha: 0.96), CGColor(red: 0.74, green: 0.52, blue: 0.08, alpha: 0.98))
            case .green:
                return (CGColor(red: 0.20, green: 0.72, blue: 0.46, alpha: 0.96), CGColor(red: 0.11, green: 0.48, blue: 0.30, alpha: 0.98))
            case .graphite:
                return (CGColor(red: 0.44, green: 0.48, blue: 0.54, alpha: 0.96), CGColor(red: 0.26, green: 0.30, blue: 0.36, alpha: 0.98))
            }
        }

        if let sym = shortcut.symbolName {
            return gradientColors(forSymbol: sym)
        }

        // Stable FNV-1a hash of the destination so each site gets a consistent, distinct palette color.
        let seed = shortcut.displayDestination.lowercased()
        var hash: UInt64 = 14695981039346656037
        for byte in seed.utf8 {
            hash ^= UInt64(byte)
            hash &*= 1099511628211
        }
        let pair = automaticShortcutGradients[Int(hash % UInt64(automaticShortcutGradients.count))]
        return (
            CGColor(red: pair.0.0, green: pair.0.1, blue: pair.0.2, alpha: 0.96),
            CGColor(red: pair.1.0, green: pair.1.1, blue: pair.1.2, alpha: 0.98)
        )
    }

    /// Renders a macOS-style rounded squircle icon for URL and customized file shortcuts,
    /// visually distinct from circular virtual folders and balanced alongside native app icons.
    public static func makeShortcutIcon(
        shortcut: ShortcutReference,
        customImage: NSImage?,
        targetSize: CGFloat = 96
    ) -> NSImage {
        let size = NSSize(width: targetSize, height: targetSize)
        return NSImage(size: size, flipped: false) { rect in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            ctx.setAllowsAntialiasing(true)
            ctx.setShouldAntialias(true)

            let inset = targetSize * 0.085
            let plateRect = rect.insetBy(dx: inset, dy: inset)
            let cornerR = plateRect.width * 0.225
            let platePath = CGPath(roundedRect: plateRect, cornerWidth: cornerR, cornerHeight: cornerR, transform: nil)

            if let customImage, customImage.isValid {
                let useLightTile = needsLightBacking(for: customImage)
                ctx.saveGState()
                ctx.addPath(platePath)
                ctx.clip()

                if useLightTile {
                    let cs = CGColorSpaceCreateDeviceRGB()
                    if let grad = CGGradient(
                        colorsSpace: cs,
                        colors: [
                            CGColor(red: 0.98, green: 0.98, blue: 0.99, alpha: 0.98),
                            CGColor(red: 0.90, green: 0.91, blue: 0.94, alpha: 0.98)
                        ] as CFArray,
                        locations: [0.0, 1.0]
                    ) {
                        ctx.drawLinearGradient(
                            grad,
                            start: CGPoint(x: plateRect.midX, y: plateRect.maxY),
                            end: CGPoint(x: plateRect.midX, y: plateRect.minY),
                            options: []
                        )
                    }
                }

                let contentRect = useLightTile ? plateRect.insetBy(dx: plateRect.width * 0.12, dy: plateRect.height * 0.12) : plateRect
                let imgSize = customImage.size
                let aspect = imgSize.width / max(1, imgSize.height)
                let drawRect: NSRect
                if aspect >= 1.0 {
                    let h = contentRect.width / aspect
                    drawRect = NSRect(x: contentRect.minX, y: contentRect.midY - h * 0.5, width: contentRect.width, height: h)
                } else {
                    let w = contentRect.height * aspect
                    drawRect = NSRect(x: contentRect.midX - w * 0.5, y: contentRect.minY, width: w, height: contentRect.height)
                }
                customImage.draw(in: drawRect, from: .zero, operation: .sourceOver, fraction: 1.0)
                ctx.restoreGState()

                let rimPath = CGPath(
                    roundedRect: plateRect.insetBy(dx: 0.75, dy: 0.75),
                    cornerWidth: max(2, cornerR - 0.75),
                    cornerHeight: max(2, cornerR - 0.75),
                    transform: nil
                )
                ctx.setStrokeColor(CGColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 0.24))
                ctx.setLineWidth(max(1.0, targetSize * 0.016))
                ctx.addPath(rimPath)
                ctx.strokePath()
                return true
            }

            // Gradient squircle tile
            let cs = CGColorSpaceCreateDeviceRGB()
            let colors = shortcutGradientColors(for: shortcut)
            ctx.saveGState()
            ctx.addPath(platePath)
            ctx.clip()
            if let grad = CGGradient(
                colorsSpace: cs,
                colors: [colors.top, colors.bottom] as CFArray,
                locations: [0.0, 1.0]
            ) {
                ctx.drawLinearGradient(
                    grad,
                    start: CGPoint(x: plateRect.midX, y: plateRect.maxY),
                    end: CGPoint(x: plateRect.midX, y: plateRect.minY),
                    options: []
                )
            }
            ctx.restoreGState()

            // Crisp inner rim highlight
            let rimPath = CGPath(
                roundedRect: plateRect.insetBy(dx: targetSize * 0.012, dy: targetSize * 0.012),
                cornerWidth: max(2, cornerR - targetSize * 0.012),
                cornerHeight: max(2, cornerR - targetSize * 0.012),
                transform: nil
            )
            ctx.setStrokeColor(CGColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 0.30))
            ctx.setLineWidth(max(1.25, targetSize * 0.02))
            ctx.addPath(rimPath)
            ctx.strokePath()

            let resolvedSymbol = shortcut.symbolName ?? ShortcutService.automaticSymbolName(for: shortcut)
            if let symName = resolvedSymbol {
                let config = NSImage.SymbolConfiguration(pointSize: targetSize * 0.39, weight: .semibold)
                if let baseSym = NSImage(systemSymbolName: symName, accessibilityDescription: shortcut.name)
                    ?? NSImage(systemSymbolName: "link", accessibilityDescription: shortcut.name),
                   let configured = baseSym.withSymbolConfiguration(config) {
                    let tinted = NSImage(size: configured.size, flipped: false) { sRect in
                        configured.draw(in: sRect)
                        NSColor.white.withAlphaComponent(0.96).set()
                        sRect.fill(using: .sourceAtop)
                        return true
                    }
                    let symSize = tinted.size
                    let symRect = NSRect(
                        x: rect.midX - symSize.width * 0.5,
                        y: rect.midY - symSize.height * 0.5,
                        width: symSize.width,
                        height: symSize.height
                    )
                    tinted.draw(in: symRect, from: .zero, operation: .sourceOver, fraction: 1.0)
                }
            } else {
                // Bold rounded monogram (like macOS Safari Favorites tiles) for web shortcuts without a custom icon.
                let monogram = ShortcutService.monogramText(for: shortcut)
                let baseFont = NSFont.systemFont(ofSize: targetSize * 0.44, weight: .bold)
                let roundedFont: NSFont = {
                    if let desc = baseFont.fontDescriptor.withDesign(.rounded),
                       let font = NSFont(descriptor: desc, size: baseFont.pointSize) {
                        return font
                    }
                    return baseFont
                }()
                let attrs: [NSAttributedString.Key: Any] = [
                    .font: roundedFont,
                    .foregroundColor: NSColor.white.withAlphaComponent(0.96)
                ]
                let attributed = NSAttributedString(string: monogram, attributes: attrs)
                let textSize = attributed.size()
                let textRect = NSRect(
                    x: rect.midX - textSize.width * 0.5,
                    y: rect.midY - textSize.height * 0.5 - targetSize * 0.01,
                    width: textSize.width,
                    height: textSize.height
                )
                attributed.draw(in: textRect)
            }

            return true
        }
    }

    /// Renders a clear warning squircle for missing file/folder shortcuts.
    public static func makeMissingShortcutIcon(targetSize: CGFloat = 96) -> NSImage {
        let size = NSSize(width: targetSize, height: targetSize)
        return NSImage(size: size, flipped: false) { rect in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            let inset = targetSize * 0.085
            let box = rect.insetBy(dx: inset, dy: inset)
            let cornerR = box.width * 0.225
            let path = CGPath(roundedRect: box, cornerWidth: cornerR, cornerHeight: cornerR, transform: nil)
            ctx.setFillColor(NSColor.systemGray.withAlphaComponent(0.32).cgColor)
            ctx.addPath(path)
            ctx.fillPath()
            ctx.setStrokeColor(NSColor.systemOrange.withAlphaComponent(0.85).cgColor)
            ctx.setLineWidth(max(2.0, targetSize * 0.03))
            ctx.setLineDash(phase: 0, lengths: [targetSize * 0.08, targetSize * 0.06])
            ctx.addPath(path)
            ctx.strokePath()

            let cfg = NSImage.SymbolConfiguration(pointSize: targetSize * 0.35, weight: .semibold)
            if let sym = NSImage(systemSymbolName: "questionmark.square.dashed", accessibilityDescription: "Missing shortcut")?
                .withSymbolConfiguration(cfg) {
                let tinted = NSImage(size: sym.size, flipped: false) { r in
                    sym.draw(in: r)
                    NSColor.systemOrange.set()
                    r.fill(using: .sourceAtop)
                    return true
                }
                let drawRect = NSRect(
                    x: rect.midX - tinted.size.width * 0.5,
                    y: rect.midY - tinted.size.height * 0.5,
                    width: tinted.size.width,
                    height: tinted.size.height
                )
                tinted.draw(in: drawRect, from: .zero, operation: .sourceOver, fraction: 1.0)
            }
            return true
        }
    }

    /// Detects transparent-background dark logos (such as black-on-transparent site favicons like GitHub/Notion)
    /// so they receive a crisp light squircle backing instead of vanishing on dark HUD backgrounds.
    private static func needsLightBacking(for image: NSImage) -> Bool {
        let sampleDim = 16
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: sampleDim,
            pixelsHigh: sampleDim,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else {
            return false
        }
        rep.size = NSSize(width: sampleDim, height: sampleDim)
        NSGraphicsContext.saveGraphicsState()
        guard let ctx = NSGraphicsContext(bitmapImageRep: rep) else {
            NSGraphicsContext.restoreGraphicsState()
            return false
        }
        NSGraphicsContext.current = ctx
        image.draw(in: NSRect(x: 0, y: 0, width: sampleDim, height: sampleDim), from: .zero, operation: .sourceOver, fraction: 1.0)
        NSGraphicsContext.restoreGraphicsState()

        var transparentCount = 0
        var visibleCount = 0
        var luminanceSum: Double = 0
        let total = sampleDim * sampleDim

        for y in 0..<sampleDim {
            for x in 0..<sampleDim {
                guard let color = rep.colorAt(x: x, y: y) else { continue }
                let alpha = color.alphaComponent
                if alpha < 0.2 {
                    transparentCount += 1
                } else if alpha > 0.35 {
                    visibleCount += 1
                    let lum = 0.2126 * Double(color.redComponent) + 0.7152 * Double(color.greenComponent) + 0.0722 * Double(color.blueComponent)
                    luminanceSum += lum
                }
            }
        }
        guard visibleCount > 0 else { return false }
        let hasSignificantTransparency = Double(transparentCount) / Double(total) >= 0.15
        let avgLuminance = luminanceSum / Double(visibleCount)
        return hasSignificantTransparency && avgLuminance < 0.35
    }
}
