import AppKit
import ImageIO
import UniformTypeIdentifiers

/// What the app needs to know about an input image. Reading it also checks that the file is an
/// image the engine can open. Only the header is read; the thumbnail is made in memory.
struct ImageInfo: Sendable, Equatable {
    /// Size as it is shown, with the EXIF orientation applied (the engine upscales it upright).
    let width: Int
    let height: Int
    let hasAlpha: Bool

    var pixels: Int { width * height }

    /// Formats the engine reads (Pillow, plus pillow-heif for HEIC).
    static let contentTypes: [UTType] = [.png, .jpeg, .tiff, .heic, .heif, .webP, .bmp]
    static let extensions: Set<String> = ["png", "jpg", "jpeg", "jpe", "tif", "tiff", "heic", "heif", "webp", "bmp"]

    static func load(_ url: URL) throws -> (ImageInfo, NSImage?) {
        let values = try? url.resourceValues(forKeys: [.isRegularFileKey])
        guard values?.isRegularFile == true, extensions.contains(url.pathExtension.lowercased()) else {
            throw AppError("“\(url.lastPathComponent)” is not a supported image. Use PNG, JPEG, HEIC, TIFF, WebP or BMP.")
        }
        let unreadable = AppError("“\(url.lastPathComponent)” can't be read as an image.")
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithURL(url as CFURL, options),
              CGImageSourceGetCount(source) > 0,
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, options) as? [CFString: Any],
              let w = (props[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
              let h = (props[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue,
              w > 0, h > 0 else { throw unreadable }
        let orientation = (props[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
        let rotated = (5...8).contains(orientation)
        let alpha = (props[kCGImagePropertyHasAlpha] as? Bool) ?? false

        let thumbOptions = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 160,
            kCGImageSourceShouldCacheImmediately: true,
        ] as CFDictionary
        let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbOptions).map {
            NSImage(cgImage: $0, size: NSSize(width: $0.width, height: $0.height))
        }
        return (ImageInfo(width: rotated ? h : w, height: rotated ? w : h, hasAlpha: alpha), thumbnail)
    }
}
