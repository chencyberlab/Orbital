import AppKit

/// Builds the coverage masks given to `NSVisualEffectView.maskImage` (the launcher's glass backdrop shapes).
///
/// A mask only needs coverage, so it is rendered once, up front, into an 8-bit alpha-only bitmap (Core Graphics
/// hands it back as an image mask; on screen it clips identically to a full-colour mask). The obvious way
/// to write one (an `NSImage` with a drawing handler) is re-rasterised by AppKit for every display it appears on,
/// in full RGBA or 64-bit colour on HDR-capable displays, and each copy is kept by the image and again by Core
/// Animation. Measured for the 694×434 pt widget-wing silhouette moved across three displays: ~45 MB that way,
/// ~1.2 MB as a single alpha-only bitmap.
@MainActor
enum AlphaMask {
    /// Backing scale to render at: the sharpest attached display, so the mask stays crisp wherever it opens.
    static var renderScale: CGFloat {
        let sharpest = NSScreen.screens.map(\.backingScaleFactor).max() ?? 2
        return min(3, max(1, sharpest))
    }

    /// Returns a mask of `size` points that is opaque inside `path` (point coordinates, origin bottom-left).
    static func image(size: CGSize, scale: CGFloat, path: CGPath, fillRule: CGPathFillRule = .evenOdd) -> NSImage {
        let pointSize = CGSize(width: max(1, ceil(size.width)), height: max(1, ceil(size.height)))
        let pixelWidth = max(1, Int(ceil(pointSize.width * scale)))
        let pixelHeight = max(1, Int(ceil(pointSize.height * scale)))

        let image: NSImage
        if let ctx = CGContext(
            data: nil,
            width: pixelWidth,
            height: pixelHeight,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceGray(),
            bitmapInfo: CGImageAlphaInfo.alphaOnly.rawValue
        ) {
            ctx.setShouldAntialias(true)
            ctx.scaleBy(x: CGFloat(pixelWidth) / pointSize.width, y: CGFloat(pixelHeight) / pointSize.height)
            ctx.addPath(path)
            ctx.setFillColor(gray: 0, alpha: 1)
            ctx.fillPath(using: fillRule)
            if let cgImage = ctx.makeImage() {
                image = NSImage(cgImage: cgImage, size: pointSize)
            } else {
                image = drawingHandlerImage(size: pointSize, path: path, fillRule: fillRule)
            }
        } else {
            image = drawingHandlerImage(size: pointSize, path: path, fillRule: fillRule)
        }
        image.capInsets = NSEdgeInsets()
        image.resizingMode = .stretch
        return image
    }

    /// Fallback if an alpha-only bitmap context can't be created (not expected on supported macOS versions).
    private static func drawingHandlerImage(size: CGSize, path: CGPath, fillRule: CGPathFillRule) -> NSImage {
        NSImage(size: size, flipped: false) { _ in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            ctx.addPath(path)
            ctx.setFillColor(gray: 0, alpha: 1)
            ctx.fillPath(using: fillRule)
            return true
        }
    }
}
