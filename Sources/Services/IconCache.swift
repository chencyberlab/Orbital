import AppKit
import Foundation
import UniformTypeIdentifiers

/// Bounded in-memory icon cache with Retina-ready downscaled variants and lazy prewarming.
/// Avoids caching oversized 1024px bitmaps while preserving crisp Retina quality and native aspect ratio.
@MainActor
public final class IconCache {
    nonisolated public static let defaultMaxItemCount = 128
    nonisolated public static let defaultMaxCostBytes = 12 * 1024 * 1024 // 12 MB upper bound
    nonisolated public static let defaultRenderPointSize: CGFloat = 96

    private let cache = NSCache<NSString, NSImage>()
    private let applicationService: ApplicationService
    private let shortcutService: ShortcutService
    private let configStore: ConfigurationStore
    private let renderPointSize: CGFloat

    public init(
        applicationService: ApplicationService,
        configStore: ConfigurationStore,
        shortcutService: ShortcutService = ShortcutService(),
        maxItemCount: Int = IconCache.defaultMaxItemCount,
        maxCostBytes: Int = IconCache.defaultMaxCostBytes,
        renderPointSize: CGFloat = IconCache.defaultRenderPointSize
    ) {
        self.applicationService = applicationService
        self.shortcutService = shortcutService
        self.configStore = configStore
        self.renderPointSize = renderPointSize
        self.cache.countLimit = maxItemCount
        self.cache.totalCostLimit = maxCostBytes
    }

    public var countLimit: Int { cache.countLimit }
    public var totalCostLimit: Int { cache.totalCostLimit }

    public func clear() {
        cache.removeAllObjects()
    }

    public func icon(for item: OrbitalItem) -> NSImage {
        switch item.kind {
        case .application(let ref):
            return icon(for: ref)
        case .shortcut(let ref):
            return shortcutIcon(for: ref)
        case .folder(let page):
            return folderIcon(for: page)
        }
    }

    public func icon(for reference: ApplicationReference) -> NSImage {
        icon(for: reference, resolution: applicationService.resolve(reference))
    }

    /// Returns the icon for an already-resolved reference, so callers that also need the resolution
    /// (missing/running badges) resolve each application only once per render.
    public func icon(for reference: ApplicationReference, resolution: ApplicationResolution) -> NSImage {
        switch resolution {
        case .available(let url), .moved(let url, _):
            let key = "app:\(url.path)" as NSString
            if let cached = cache.object(forKey: key) {
                return cached
            }
            let bounded: NSImage = autoreleasepool {
                let raw = NSWorkspace.shared.icon(forFile: url.path)
                return normalizedIcon(from: raw, targetPointSize: renderPointSize)
            }
            cache.setObject(bounded, forKey: key, cost: estimatedBytes(for: bounded))
            return bounded
        case .missing:
            let key = "missing:default" as NSString
            if let cached = cache.object(forKey: key) {
                return cached
            }
            let missing = OrbitalSymbols.makeMissingAppIcon(targetSize: renderPointSize)
            cache.setObject(missing, forKey: key, cost: estimatedBytes(for: missing))
            return missing
        }
    }

    public func folderIcon(for page: OrbitalPage) -> NSImage {
        let keyStr = "folder:\(page.id.uuidString):\(page.customIconFilename ?? ""):\(page.symbolName ?? ""):\(min(page.directItemCount, 3))"
        let key = keyStr as NSString
        if let cached = cache.object(forKey: key) {
            return cached
        }

        var customImage: NSImage?
        if let filename = page.customIconFilename,
           let url = configStore.customIconURL(for: filename),
           FileManager.default.fileExists(atPath: url.path) {
            customImage = NSImage(contentsOf: url)
        }

        let rendered = OrbitalSymbols.makeFolderIcon(
            page: page,
            customImage: customImage,
            targetSize: renderPointSize
        )
        cache.setObject(rendered, forKey: key, cost: estimatedBytes(for: rendered))
        return rendered
    }

    public func shortcutIcon(for reference: ShortcutReference) -> NSImage {
        shortcutIcon(for: reference, resolution: shortcutService.resolve(reference))
    }

    /// Returns the icon for an already-resolved shortcut reference.
    /// File/folder shortcuts without a custom icon or symbol use their native macOS Finder icon.
    public func shortcutIcon(for reference: ShortcutReference, resolution: ShortcutResolution) -> NSImage {
        switch resolution {
        case .missing:
            let key = "shortcut:missing" as NSString
            if let cached = cache.object(forKey: key) {
                return cached
            }
            let missing = OrbitalSymbols.makeMissingShortcutIcon(targetSize: renderPointSize)
            cache.setObject(missing, forKey: key, cost: estimatedBytes(for: missing))
            return missing

        case .availableFile(let url, let isDirectory) where reference.customIconFilename == nil && reference.symbolName == nil:
            // Finder's real icon for a file means reading it, which can hang on an unreachable network share;
            // network items get the standard icon for their type instead (no file access at all).
            let onSlowVolume = shortcutService.isSlowPath(url.path)
            let contentType: UTType = isDirectory
                ? .folder
                : (UTType(filenameExtension: url.pathExtension) ?? .data)
            let key = (onSlowVolume ? "shortcut:type:\(contentType.identifier)" : "shortcut:file:\(url.path)") as NSString
            if let cached = cache.object(forKey: key) {
                return cached
            }
            let bounded: NSImage = autoreleasepool {
                let raw = onSlowVolume
                    ? NSWorkspace.shared.icon(for: contentType)
                    : NSWorkspace.shared.icon(forFile: url.path)
                return normalizedIcon(from: raw, targetPointSize: renderPointSize)
            }
            cache.setObject(bounded, forKey: key, cost: estimatedBytes(for: bounded))
            return bounded

        case .availableURL, .availableFile:
            let accentKey = reference.badgeAccent?.rawValue ?? ""
            let keyStr = "shortcut:\(reference.targetKind.rawValue):\(reference.target):\(reference.name):\(reference.customIconFilename ?? ""):\(reference.symbolName ?? ""):\(accentKey)"
            let key = keyStr as NSString
            if let cached = cache.object(forKey: key) {
                return cached
            }

            // Flatten the tile into one bounded bitmap. A drawing-handler image would keep the decoded custom
            // image alive (and re-run its sampling on every redraw), so the real memory per entry would be
            // several times the cost NSCache is told about.
            let rendered: NSImage = autoreleasepool {
                var customImage: NSImage?
                if let filename = reference.customIconFilename,
                   let url = configStore.customIconURL(for: filename),
                   FileManager.default.fileExists(atPath: url.path) {
                    customImage = NSImage(contentsOf: url)
                }
                let tile = OrbitalSymbols.makeShortcutIcon(
                    shortcut: reference,
                    customImage: customImage,
                    targetSize: renderPointSize
                )
                return normalizedIcon(from: tile, targetPointSize: renderPointSize)
            }
            cache.setObject(rendered, forKey: key, cost: estimatedBytes(for: rendered))
            return rendered
        }
    }

    /// Prewarms icons for a page (e.g. root page at startup or after config edits) so first open has no icon flash.
    public func prewarm(page: OrbitalPage, maxItems: Int = 48) {
        var count = 0
        for ring in page.rings {
            for item in ring.items {
                if count >= maxItems { return }
                _ = icon(for: item)
                count += 1
            }
        }
    }

    /// Normalizes an NSImage into a Retina-ready (2x scale) aspect-preserving image bounded to `targetPointSize`.
    private func normalizedIcon(from source: NSImage, targetPointSize: CGFloat) -> NSImage {
        let pixelDim = Int(targetPointSize * 2) // 256×256 px supports crisp 2x Retina up to 128pt icons
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: pixelDim,
            pixelsHigh: pixelDim,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else {
            return source
        }
        rep.size = NSSize(width: targetPointSize, height: targetPointSize)

        NSGraphicsContext.saveGraphicsState()
        guard let ctx = NSGraphicsContext(bitmapImageRep: rep) else {
            NSGraphicsContext.restoreGraphicsState()
            return source
        }
        NSGraphicsContext.current = ctx
        ctx.imageInterpolation = .high

        let srcSize = source.size
        let aspect = (srcSize.width > 0 && srcSize.height > 0) ? (srcSize.width / srcSize.height) : 1.0
        let drawRect: NSRect
        if aspect >= 1.0 {
            let h = targetPointSize / aspect
            drawRect = NSRect(x: 0, y: (targetPointSize - h) * 0.5, width: targetPointSize, height: h)
        } else {
            let w = targetPointSize * aspect
            drawRect = NSRect(x: (targetPointSize - w) * 0.5, y: 0, width: w, height: targetPointSize)
        }
        source.draw(in: drawRect, from: .zero, operation: .sourceOver, fraction: 1.0)
        NSGraphicsContext.restoreGraphicsState()

        let result = NSImage(size: NSSize(width: targetPointSize, height: targetPointSize))
        result.addRepresentation(rep)
        return result
    }

    private func estimatedBytes(for image: NSImage) -> Int {
        if let rep = image.representations.first as? NSBitmapImageRep {
            return rep.pixelsWide * rep.pixelsHigh * 4
        }
        let px = Int(renderPointSize * 2)
        return px * px * 4
    }
}
