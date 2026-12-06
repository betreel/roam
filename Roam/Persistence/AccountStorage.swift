import CryptoKit
import Foundation

/// Per-account local storage for non-sensitive drafts and caches. Each account has its own
/// directory, so data never mixes between accounts; signing out or deleting the account clears it.
/// Credentials and tokens never go here (sessions live in the Keychain via the auth client).
final class AccountStorage: @unchecked Sendable {
    private let root: URL
    private let fileManager = FileManager.default
    // Encoding and filesystem changes are serialized, including clear versus asset writes.
    private let lock = NSRecursiveLock()
    /// Saved copies written (and read) off the main thread, in order, so encoding them doesn't hold up the screen.
    private let background = DispatchQueue(label: "roam.account-storage", qos: .utility)
    /// A fresh encoder per write, so encoding can happen outside the lock.
    private static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var container = encoder.singleValueContainer()
            try container.encode(RoamJSON.formatDate(date))
        }
        return encoder
    }
    private let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            let string = try container.decode(String.self)
            guard let date = RoamJSON.parseDate(string) else { throw DecodingError.dataCorruptedError(in: container, debugDescription: "Invalid stored date") }
            return date
        }
        return decoder
    }()

    init(root: URL? = nil) {
        let base = root ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Roam", isDirectory: true)
        self.root = base.appendingPathComponent("Accounts", isDirectory: true)
    }

    func directory(for userID: UUID) -> URL {
        root.appendingPathComponent(userID.uuidString.lowercased(), isDirectory: true)
    }

    private func url(_ name: String, userID: UUID) -> URL {
        directory(for: userID).appendingPathComponent("\(name).json")
    }

    func write<T: Encodable>(_ value: T, name: String, userID: UUID) throws {
        // Encoded before taking the lock, so a big write in the background doesn't hold up reads on the main thread.
        let data = try Self.makeEncoder().encode(value)
        lock.lock(); defer { lock.unlock() }
        let directory = directory(for: userID)
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        try data.write(to: url(name, userID: userID), options: [.atomic, .completeFileProtection])
    }

    func read<T: Decodable>(_ type: T.Type, name: String, userID: UUID) -> T? {
        lock.lock(); defer { lock.unlock() }
        guard let data = try? Data(contentsOf: url(name, userID: userID)) else { return nil }
        return try? decoder.decode(type, from: data)
    }

    /// Writes off the main thread, after any earlier background writes. For copies kept for next time, where a failed
    /// write only means opening on an older copy.
    func writeInBackground<T: Encodable & Sendable>(_ value: T, name: String, userID: UUID) {
        background.async { try? self.write(value, name: name, userID: userID) }
    }

    /// Reads off the main thread, after any background writes already asked for.
    func readInBackground<T: Decodable & Sendable>(_ type: T.Type, name: String, userID: UUID) async -> T? {
        await withCheckedContinuation { continuation in
            background.async { continuation.resume(returning: self.read(type, name: name, userID: userID)) }
        }
    }

    func remove(name: String, userID: UUID) {
        lock.lock(); defer { lock.unlock() }
        try? fileManager.removeItem(at: url(name, userID: userID))
    }

    func names(userID: UUID, prefix: String) -> [String] {
        lock.lock(); defer { lock.unlock() }
        let items = (try? fileManager.contentsOfDirectory(atPath: directory(for: userID).path)) ?? []
        return items.filter { $0.hasPrefix(prefix) && $0.hasSuffix(".json") }.map { String($0.dropLast(5)) }.sorted()
    }

    func clearAccount(_ userID: UUID) {
        // Background writes already asked for land first, so none of them puts a file back after this.
        background.sync {}
        lock.lock(); defer { lock.unlock() }
        try? fileManager.removeItem(at: directory(for: userID))
    }

    func clearAll() {
        background.sync {}
        lock.lock(); defer { lock.unlock() }
        try? fileManager.removeItem(at: root)
    }

    /// Deletes files untouched for longer than `lifetime` (30-day draft expiry).
    func purgeExpired(userID: UUID, prefix: String, lifetime: TimeInterval, now: Date = Date()) {
        lock.lock(); defer { lock.unlock() }
        let directory = directory(for: userID)
        for name in names(userID: userID, prefix: prefix) {
            let fileURL = directory.appendingPathComponent("\(name).json")
            let modified = (try? fileManager.attributesOfItem(atPath: fileURL.path)[.modificationDate] as? Date) ?? now
            if now.timeIntervalSince(modified) > lifetime { try? fileManager.removeItem(at: fileURL) }
        }
    }

    /// Keeps the `keeping` most recently written files with this prefix and deletes the rest.
    /// The file dates are read without holding the lock; only the removals take it.
    func trimOldest(userID: UUID, prefix: String, keeping: Int) {
        let directory = directory(for: userID)
        let files = names(userID: userID, prefix: prefix).map { directory.appendingPathComponent("\($0).json") }
        guard files.count > keeping else { return }
        let dated = files.map { ($0, (try? fileManager.attributesOfItem(atPath: $0.path)[.modificationDate] as? Date) ?? .distantPast) }
        for (fileURL, _) in dated.sorted(by: { $0.1 < $1.1 }).prefix(files.count - keeping) {
            lock.lock(); try? fileManager.removeItem(at: fileURL); lock.unlock()
        }
    }

    /// Hash the caller's stable draft identity so it cannot become a filesystem path.
    private func photoDirectory(draftID: String, userID: UUID) -> URL {
        let key = SHA256.hash(data: Data(draftID.utf8)).map { String(format: "%02x", $0) }.joined()
        return directory(for: userID).appendingPathComponent("PhotoDrafts", isDirectory: true)
            .appendingPathComponent(key, isDirectory: true)
    }

    func writePhotoDraft<T: Encodable>(_ value: T, draftID: String, userID: UUID) throws {
        lock.lock(); defer { lock.unlock() }
        let directory = photoDirectory(draftID: draftID, userID: userID)
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        try Self.makeEncoder().encode(value).write(to: directory.appendingPathComponent("manifest.json"), options: [.atomic, .completeFileProtection])
    }

    func readPhotoDraft<T: Decodable>(_ type: T.Type, draftID: String, userID: UUID) -> T? {
        lock.lock(); defer { lock.unlock() }
        let url = photoDirectory(draftID: draftID, userID: userID).appendingPathComponent("manifest.json")
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? decoder.decode(type, from: data)
    }

    func writePhoto(_ data: Data, assetID: UUID, draftID: String, userID: UUID) throws {
        lock.lock(); defer { lock.unlock() }
        let directory = photoDirectory(draftID: draftID, userID: userID)
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent(assetID.uuidString.lowercased()).appendingPathExtension("jpg")
        try data.write(to: url, options: [.atomic, .completeFileProtection])
    }

    func photoData(assetID: UUID, draftID: String, userID: UUID) -> Data? {
        lock.lock(); defer { lock.unlock() }
        let url = photoDirectory(draftID: draftID, userID: userID)
            .appendingPathComponent(assetID.uuidString.lowercased()).appendingPathExtension("jpg")
        return try? Data(contentsOf: url)
    }

    func removePhoto(assetID: UUID, draftID: String, userID: UUID) {
        lock.lock(); defer { lock.unlock() }
        let url = photoDirectory(draftID: draftID, userID: userID)
            .appendingPathComponent(assetID.uuidString.lowercased()).appendingPathExtension("jpg")
        try? fileManager.removeItem(at: url)
    }

    func removePhotoDraft(draftID: String, userID: UUID) {
        lock.lock(); defer { lock.unlock() }
        try? fileManager.removeItem(at: photoDirectory(draftID: draftID, userID: userID))
    }

    /// Expire a manifest and its bytes together. Asset writes never extend the draft's lifetime.
    func purgeExpiredPhotoDrafts(userID: UUID, lifetime: TimeInterval = Limits.draftLifetime, now: Date = Date()) {
        lock.lock(); defer { lock.unlock() }
        let directory = directory(for: userID).appendingPathComponent("PhotoDrafts", isDirectory: true)
        let drafts = (try? fileManager.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        for draft in drafts {
            let manifest = draft.appendingPathComponent("manifest.json")
            let json = (try? Data(contentsOf: manifest)).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
            let saved = (json?["updatedAt"] as? String).flatMap(RoamJSON.parseDate)
            let modified = (try? fileManager.attributesOfItem(atPath: draft.path)[.modificationDate] as? Date) ?? now
            if now.timeIntervalSince(saved ?? modified) > lifetime { try? fileManager.removeItem(at: draft) }
        }
    }
}
