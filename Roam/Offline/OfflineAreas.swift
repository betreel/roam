import CryptoKit
import Foundation

/// A city or country page's server parts as they last loaded (friends who've been, Roam's suggestions), so the page opens
/// offline. One small file per place in the signed-in account's storage; the oldest go beyond `limit`.
struct OfflineArea: Codable, Sendable {
    nonisolated static let limit = 300
    nonisolated static let filePrefix = "offline-area-"

    var friends: [FriendAreaActivity]?
    var places: [DiscoverPlace]?
    var cities: [DiscoverCity]?

    /// Area keys hold names and punctuation, so the file is named by a hash of the key.
    nonisolated static func name(_ key: String) -> String {
        filePrefix + SHA256.hash(data: Data(key.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
    }

    @MainActor static func read(_ key: String, storage: AccountStorage, userID: UUID?) -> OfflineArea? {
        guard let userID else { return nil }
        return storage.read(OfflineArea.self, name: name(key), userID: userID)
    }

    /// Merges what loaded this time into the kept copy, off the main thread.
    @MainActor static func keep(_ key: String, storage: AccountStorage, userID: UUID?, change: @escaping @Sendable (inout OfflineArea) -> Void) {
        guard let userID else { return }
        let file = name(key)
        Task.detached(priority: .utility) {
            var area = storage.read(OfflineArea.self, name: file, userID: userID) ?? OfflineArea()
            change(&area)
            do { try storage.write(area, name: file, userID: userID) } catch { Log.error("offline.area_save", error); return }
            storage.trimOldest(userID: userID, prefix: filePrefix, keeping: limit)
        }
    }
}

extension ForYouModel {
    /// Offline: the suggestions as they last loaded here, in place of the failure.
    func showKept(_ places: [DiscoverPlace]?) {
        guard case .failed = phase, let places, !places.isEmpty else { return }
        replacePlaces(places)
    }

    func showKept(cities: [DiscoverCity]?) {
        guard case .failed = cityPhase, let cities, !cities.isEmpty else { return }
        replaceCities(cities)
    }
}

/// Holds a value across a view's redraws without redrawing it when set (a read kept for the page's life).
final class Box<Value> {
    var value: Value
    init(_ value: Value) { self.value = value }
}
