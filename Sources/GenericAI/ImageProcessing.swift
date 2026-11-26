import Foundation
#if canImport(ImageIO)
import ImageIO
import UniformTypeIdentifiers
#endif

public extension Media {
    /// Pixel size of a data image, if it can be decoded.
    var pixelSize: (width: Int, height: Int)? {
        #if canImport(ImageIO)
        guard case .data(let d) = source, isImage,
              let src = CGImageSourceCreateWithData(d as CFData, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int,
              let h = props[kCGImagePropertyPixelHeight] as? Int else { return nil }
        return (w, h)
        #else
        return nil
        #endif
    }

    /// Downscales a data image so its longest edge is at most `maxDimension` pixels.
    /// PNGs stay PNG; everything else is re-encoded as JPEG at `jpegQuality`.
    /// Returns `self` unchanged for URL images, non-images, images already small enough,
    /// or platforms without ImageIO.
    func resized(maxDimension: Int, jpegQuality: Double = 0.85) -> Media {
        #if canImport(ImageIO)
        guard case .data(let d) = source, isImage, maxDimension > 0,
              let size = pixelSize, Swift.max(size.width, size.height) > maxDimension,
              let src = CGImageSourceCreateWithData(d as CFData, nil) else { return self }
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxDimension,
        ]
        guard let img = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else { return self }
        let png = mimeType == "image/png"
        let type = (png ? UTType.png : UTType.jpeg).identifier as CFString
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out, type, 1, nil) else { return self }
        CGImageDestinationAddImage(dest, img, (png ? [:] : [kCGImageDestinationLossyCompressionQuality: jpegQuality]) as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return self }
        var m = self
        m.source = .data(out as Data)
        m.mimeType = png ? "image/png" : "image/jpeg"
        return m
        #else
        return self
        #endif
    }
}

extension ChatRequest {
    /// Applies `maxImageDimension`, and — for APIs without native detail control —
    /// downscales images according to their effective `ImageDetail`.
    func preparingImages(nativeDetail: Bool) -> ChatRequest {
        var r = self
        func prep(_ m: Media) -> Media {
            guard m.isImage else { return m }
            var m = m
            if m.detail == nil { m.detail = imageDetail }
            var limit = maxImageDimension
            if !nativeDetail, let f = m.detail?.fallbackMaxDimension { limit = Swift.min(limit ?? f, f) }
            if let limit { m = m.resized(maxDimension: limit) }
            return m
        }
        func prep(_ parts: [Part]) -> [Part] {
            parts.map { p in
                switch p {
                case .media(let m): return .media(prep(m))
                case .toolResult(var t): t.content = prep(t.content); return .toolResult(t)
                default: return p
                }
            }
        }
        r.messages = messages.map { Message($0.role, parts: prep($0.parts)) }
        return r
    }
}
