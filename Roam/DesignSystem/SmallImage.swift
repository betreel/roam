import ImageIO
import UIKit

/// Small pictures (profile circles, list thumbnails) are unpacked at the size they're shown instead of the photo's full
/// size, about 30–75× less memory each. The size is the shown size times the screen's pixel density, rounded up to a
/// few fixed steps, so a small picture always has at least as many pixels as the screen draws: never soft.
enum SmallImage {
    /// The steps small pictures are unpacked at; bigger than the last, the full image is used.
    static let steps = [128, 256, 512]

    /// The step for something shown `points` wide on a screen of `scale`, or nil when it needs the full image.
    static func step(points: CGFloat, scale: CGFloat) -> Int? {
        let needed = Int((points * scale).rounded(.up))
        return steps.first { $0 >= needed }
    }

    /// A picture's data unpacked at no more than `maxPixel` on its longest side, the right way up.
    static func decode(_ data: Data, maxPixel: Int) -> UIImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return UIImage(cgImage: image)
    }
}
