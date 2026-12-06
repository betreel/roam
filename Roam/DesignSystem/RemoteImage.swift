import CryptoKit
import SwiftUI
import UIKit

/// Loads private media through the media service (signed/authorized reads). Each photo is kept in memory and on the phone
/// (the app's Caches folder, under its storage path), so it shows straight away next time, even after a restart; signing
/// out (or another account signing in) wipes them. Memory holds up to 100 MB of unpacked photos and the phone 250 MB of
/// files; past that, the photos viewed longest ago go first.
@MainActor
@Observable
final class ImageStore {
    private let media: (any MediaService)?
    private let cache = ImageMemoryCache<String>(megabytes: 100)
    private var failures: Set<String> = []
    private struct Flight {
        let id: UUID
        let generation: Int
        let task: Task<UIImage?, Never>
    }
    private var inFlight: [String: Flight] = [:]
    private(set) var generation = 0

    init(media: (any MediaService)?) {
        self.media = media
        Self.trim()
        // Leaving the app is a quiet moment to bring the folder back under its limit.
        background = NotificationCenter.default.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil,
                                                            queue: .main) { _ in Self.trim() }
    }

    private var background: NSObjectProtocol?

    func cached(_ path: String) -> UIImage? { cache[path] }

    /// Small versions (`SmallImage`), kept apart from the full photos: 20 MB holds hundreds of profile pictures.
    private let smallCache = ImageMemoryCache<String>(megabytes: 20)
    private var smallInFlight: [String: Task<UIImage?, Never>] = [:]

    /// What's in memory for a spot `maxPixel` wide: the full photo if it's already unpacked, else the small version.
    func cached(_ path: String, maxPixel: Int?) -> UIImage? {
        guard let maxPixel else { return cache[path] }
        return cache[path] ?? smallCache["\(path)@\(maxPixel)"]
    }

    /// A photo for a spot `maxPixel` wide (nil: full size). Reuses the full photo when it's already unpacked; otherwise
    /// unpacks just what the spot needs from the saved file, downloading it first if needed (and keeping it on the phone).
    func image(for path: String, maxPixel: Int?) async -> UIImage? {
        guard let maxPixel, media != nil else { return await image(for: path) }
        if let full = cache[path] { return Task.isCancelled ? nil : full }
        let key = "\(path)@\(maxPixel)"
        if let small = smallCache[key] { return Task.isCancelled ? nil : small }
        let task: Task<UIImage?, Never>
        if let pending = smallInFlight[key] { task = pending }
        else {
            let file = Self.file(for: path), media = media
            task = Task<UIImage?, Never> {
                let span = Log.span("image.uploaded", ["size": "small"])
                if let data = await Self.readData(file), let small = await SmallImage.unpack(data, maxPixel: maxPixel) {
                    span.end(["from": "phone"])
                    return small
                }
                guard let data = try? await media?.imageData(path: path) else {
                    if !Task.isCancelled { span.end(["from": "server", "ok": "false"]) }
                    return nil
                }
                Self.write(data, to: file)
                span.end(["from": "server", "kb": "\(data.count / 1024)"])
                return await SmallImage.unpack(data, maxPixel: maxPixel)
            }
            smallInFlight[key] = task
        }
        let flightGeneration = generation
        let image = await task.value
        smallInFlight[key] = nil
        guard generation == flightGeneration else { return nil }
        if let image { smallCache[key] = image }
        return Task.isCancelled ? nil : image
    }

    func hasFailed(_ path: String) -> Bool { failures.contains(path) }

    func image(for path: String) async -> UIImage? {
        if let image = cache[path] { return Task.isCancelled ? nil : image }
        guard let media else { return nil }
        let flight: Flight
        if let pending = inFlight[path] { flight = pending }
        else {
            failures.remove(path)
            let file = Self.file(for: path)
            let task = Task<UIImage?, Never> {
                // How long a photo took and where it came from (memory hits aren't logged).
                let span = Log.span("image.uploaded")
                // On the phone already: no download.
                if let saved = await Self.read(file) {
                    span.end(["from": "phone"])
                    return saved
                }
                guard let data = try? await media.imageData(path: path), let image = await SmallImage.unpack(data, maxPixel: nil) else {
                    if !Task.isCancelled { span.end(["from": "server", "ok": "false"]) }
                    return nil
                }
                Self.write(data, to: file)
                span.end(["from": "server", "kb": "\(data.count / 1024)"])
                return image
            }
            flight = Flight(id: UUID(), generation: generation, task: task)
            inFlight[path] = flight
        }
        let image = await flight.task.value
        guard generation == flight.generation else { return nil }
        if inFlight[path]?.id == flight.id {
            inFlight[path] = nil
            if let image { cache[path] = image } else { failures.insert(path) }
        }
        return Task.isCancelled ? nil : cache[path]
    }

    /// Downloads photos before they're on screen (the next posts in a feed), so they're there when scrolled to.
    func prefetch(_ paths: [String]) {
        for path in paths where cache[path] == nil && inFlight[path] == nil && !failures.contains(path) {
            Task(priority: .utility) { _ = await image(for: path) }
        }
    }

    /// Whose photos the folder holds, so a restart keeps them and only a different account (or signing out) wipes them.
    private static let ownerKey = "imageStore.owner"

    /// Called when someone signs in, including when the app restores the session at launch: the saved photos stay if
    /// they're this account's.
    func signedIn(_ owner: UUID) {
        if UserDefaults.standard.string(forKey: Self.ownerKey) != owner.uuidString { clear() }
        UserDefaults.standard.set(owner.uuidString, forKey: Self.ownerKey)
    }

    func clear() {
        generation += 1
        UserDefaults.standard.removeObject(forKey: Self.ownerKey)
        Self.wipe()
        cache.removeAll()
        smallCache.removeAll()
        smallInFlight.values.forEach { $0.cancel() }
        smallInFlight.removeAll()
        failures.removeAll()
        inFlight.values.forEach { $0.task.cancel() }
        inFlight.removeAll()
    }

    func store(_ image: UIImage, for path: String, generation expectedGeneration: Int? = nil) {
        guard expectedGeneration.map({ $0 == generation }) ?? true else { return }
        inFlight.removeValue(forKey: path)?.task.cancel()
        failures.remove(path)
        cache[path] = image
        if let data = image.jpegData(compressionQuality: 0.9) { Self.write(data, to: Self.file(for: path)) }
    }

    // MARK: On the phone

    private static let folder = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("roam-photos", isDirectory: true)

    /// A photo's file, named by a hash of its storage path (which never changes, unlike its signed download link).
    private static func file(for path: String) -> URL {
        let name = SHA256.hash(data: Data(path.utf8)).map { String(format: "%02x", $0) }.joined()
        return folder.appendingPathComponent(name)
    }

    /// The most the folder keeps; past it, the photos viewed longest ago are deleted.
    private static let diskLimit = 250 * 1024 * 1024

    /// The saved file's bytes, marked as just viewed.
    private static func readData(_ file: URL) async -> Data? {
        await Task.detached(priority: .userInitiated) {
            guard let data = try? Data(contentsOf: file) else { return nil }
            try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: file.path)
            return data
        }.value
    }

    private static func read(_ file: URL) async -> UIImage? {
        await Task.detached(priority: .userInitiated) {
            guard let data = try? Data(contentsOf: file) else { return nil }
            // Marks it as just viewed, so trimming keeps it.
            try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: file.path)
            guard let image = UIImage(data: data) else { return nil }
            return image.preparingForDisplay() ?? image
        }.value
    }

    /// Deletes the photos viewed longest ago until the folder is under its limit.
    nonisolated private static func trim() {
        Task.detached(priority: .background) {
            let keys: [URLResourceKey] = [.contentModificationDateKey, .totalFileAllocatedSizeKey]
            guard let files = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys) else { return }
            let entries = files.compactMap { file -> (url: URL, date: Date, size: Int)? in
                guard let values = try? file.resourceValues(forKeys: Set(keys)) else { return nil }
                return (file, values.contentModificationDate ?? .distantPast, values.totalFileAllocatedSize ?? 0)
            }
            var total = entries.reduce(0) { $0 + $1.size }
            guard total > diskLimit else { return }
            var removed = 0
            for entry in entries.sorted(by: { $0.date < $1.date }) where total > diskLimit {
                try? FileManager.default.removeItem(at: entry.url)
                total -= entry.size
                removed += 1
            }
            Log.action("image.cache_trimmed", ["removed": "\(removed)", "kept_mb": "\(total / 1024 / 1024)"])
        }
    }

    private static func write(_ data: Data, to file: URL) {
        Task.detached(priority: .utility) {
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try? data.write(to: file, options: .atomic)
        }
    }

    private static func wipe() {
        Task.detached(priority: .utility) { try? FileManager.default.removeItem(at: folder) }
    }
}

/// Visit photo with loading, error (tap to retry) and missing states; never a stock image.
struct RemoteImageView: View {
    let path: String?
    var contentMode: ContentMode = .fill
    var accessibilityLabel: String = "Visit photo"
    /// Set for small spots (list thumbnails): the photo is unpacked at this size instead of in full (`SmallImage`).
    var shownSize: CGFloat? = nil
    /// Called once the photo shows, or once it's given up on.
    var onSettled: (() -> Void)? = nil
    @Environment(\.displayScale) private var displayScale
    private var maxPixel: Int? { shownSize.flatMap { SmallImage.step(points: $0, scale: displayScale) } }

    @Environment(ImageStore.self) private var store
    @State private var image: UIImage?
    @State private var failed = false
    @State private var attempt = 0
    @State private var loadedIdentity: String?
    @State private var activeRequest = UUID()
    private var identity: String { "\(path ?? "-")-\(attempt)-\(store.generation)" }

    var body: some View {
        ZStack {
            Rectangle().fill(Theme.subtleFill)
            // A photo already in memory shows on the first frame, not after a blank one.
            if let image = (loadedIdentity == identity ? image : nil) ?? path.flatMap({ store.cached($0, maxPixel: maxPixel) }) {
                Image(uiImage: image)
                    .resizable()
                    .aspectRatio(contentMode: contentMode)
                    .accessibilityLabel(accessibilityLabel)
            } else if (failed && loadedIdentity == identity) || path == nil {
                Button {
                    attempt += 1
                } label: {
                    VStack(spacing: 4) {
                        Image(systemName: "photo.badge.exclamationmark")
                        Text(path == nil ? "No photo" : "Photo unavailable · Retry").font(.caption2)
                    }
                    .foregroundStyle(Theme.secondaryText)
                }.tapID("remoteimage.photo-badge-exclamationmark")
                .disabled(path == nil)
                .accessibilityLabel(path == nil ? "No photo" : "Photo unavailable. Retry")
            } else {
                // Loading: just the plain tile, no spinner.
                Color.clear.accessibilityLabel("Loading photo")
            }
        }
        .clipped()
        .task(id: identity) {
            let request = UUID(), currentIdentity = identity
            activeRequest = request
            image = nil
            loadedIdentity = nil
            failed = false
            guard let path else { return }
            let loaded = await store.image(for: path, maxPixel: maxPixel)
            guard !Task.isCancelled, activeRequest == request, currentIdentity == identity else { return }
            image = loaded
            failed = loaded == nil
            loadedIdentity = currentIdentity
        }
        .onChange(of: path == nil || loadedIdentity == identity, initial: true) { _, settled in if settled { onSettled?() } }
    }
}

/// Circular avatar with initials fallback when no photo exists or loading fails.
struct AvatarView: View {
    let member: MemberSummary
    var size: CGFloat = 44

    @Environment(ImageStore.self) private var store
    @State private var image: UIImage?
    @State private var loadedIdentity: String?
    @State private var activeRequest = UUID()
    /// The avatar and its initials grow with Dynamic Type, up to 125%, so rows stay balanced.
    @ScaledMetric(relativeTo: .body) private var textScale: CGFloat = 1
    private var identity: String { "\(member.id.uuidString)-\(member.avatarPath ?? "-")-\(store.generation)" }
    private var scaledSize: CGFloat { size * min(max(textScale, 1), 1.25) }
    @Environment(\.displayScale) private var displayScale
    /// Unpacked at the circle's size, not the photo's (`SmallImage`).
    private var maxPixel: Int? { SmallImage.step(points: scaledSize, scale: displayScale) }

    var body: some View {
        ZStack {
            Circle().fill(Theme.accentFill)
            // A picture already in memory shows on the first frame instead of the initials flashing first.
            if let image = (loadedIdentity == identity ? image : nil) ?? member.avatarPath.flatMap({ store.cached($0, maxPixel: maxPixel) }) {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                Text(initials)
                    .font(.system(size: scaledSize * 0.38, weight: .semibold, design: .rounded))
                    .foregroundStyle(Theme.accent)
            }
        }
        .frame(width: scaledSize, height: scaledSize)
        .clipShape(Circle())
        .accessibilityHidden(true)
        .task(id: identity) {
            let request = UUID(), currentIdentity = identity
            activeRequest = request
            image = nil
            loadedIdentity = nil
            guard let path = member.avatarPath else { return }
            let loaded = await store.image(for: path, maxPixel: maxPixel)
            guard !Task.isCancelled, activeRequest == request, currentIdentity == identity else { return }
            image = loaded
            loadedIdentity = currentIdentity
        }
    }

    private var initials: String {
        let parts = member.displayName.split(separator: " ").prefix(2)
        let letters = parts.compactMap { $0.first }.map(String.init).joined()
        return letters.isEmpty ? String(member.handle.prefix(1)).uppercased() : letters.uppercased()
    }
}
