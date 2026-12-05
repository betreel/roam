import UIKit

/// Pictures ready to draw, kept in memory up to a size limit. Each counts by its unpacked size (a phone photo is 5–8 MB
/// once decoded), so a long scroll can't fill memory until iOS closes the app; the least recently used go first, and
/// iOS empties it when the phone is short of memory.
final class ImageMemoryCache<Key: Hashable>: @unchecked Sendable {
    private let storage = NSCache<Box, UIImage>()

    init(megabytes: Int) {
        storage.totalCostLimit = megabytes * 1024 * 1024
    }

    subscript(key: Key) -> UIImage? {
        get { storage.object(forKey: Box(key)) }
        set {
            if let newValue { storage.setObject(newValue, forKey: Box(key), cost: Self.bytes(newValue)) }
            else { storage.removeObject(forKey: Box(key)) }
        }
    }

    func removeAll() { storage.removeAllObjects() }

    private static func bytes(_ image: UIImage) -> Int {
        guard let cgImage = image.cgImage else { return Int(image.size.width * image.size.height * image.scale * image.scale * 4) }
        return cgImage.bytesPerRow * cgImage.height
    }

    /// NSCache needs object keys.
    private final class Box: NSObject {
        let key: Key
        init(_ key: Key) { self.key = key }
        override var hash: Int { key.hashValue }
        override func isEqual(_ object: Any?) -> Bool { (object as? Box)?.key == key }
    }
}
