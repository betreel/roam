import Foundation

/// Place pages kept on the phone so they open offline: every page opened online, plus the offline pack (`OfflinePack`).
/// One small file per place in the signed-in account's storage, so signing out wipes them.
@MainActor
final class OfflinePlaces {
    /// Beyond this many, the pages saved longest ago go first.
    nonisolated static let limit = 1_500
    nonisolated static let filePrefix = "offline-place-"
    private static let packFile = "offline-pack"

    struct PackTimes: Codable, Sendable {
        var lastFull: Date?
        var lastTrips: Date?
    }

    private let storage: AccountStorage

    /// The signed-in account; nil when signed out (nothing is read or kept).
    var userID: UUID?

    init(storage: AccountStorage) {
        self.storage = storage
    }

    func detail(_ experienceID: UUID) -> ExperienceDetail? {
        guard let userID else { return nil }
        return storage.read(ExperienceDetail.self, name: Self.name(experienceID), userID: userID)
    }

    /// Writes the pages off the main thread, then trims to `limit`.
    func keep(_ details: [ExperienceDetail]) async {
        guard let userID, !details.isEmpty else { return }
        let storage = storage
        await Task.detached(priority: .utility) {
            for detail in details {
                do { try storage.write(detail, name: Self.name(detail.summary.id), userID: userID) }
                catch { Log.error("offline.place_save", error); return }
            }
            storage.trimOldest(userID: userID, prefix: Self.filePrefix, keeping: Self.limit)
        }.value
    }

    var packTimes: PackTimes {
        guard let userID else { return PackTimes() }
        return storage.read(PackTimes.self, name: Self.packFile, userID: userID) ?? PackTimes()
    }

    func markPacked(full: Bool, at date: Date = .now) {
        guard let userID else { return }
        var times = packTimes
        if full { times.lastFull = date }
        times.lastTrips = date
        try? storage.write(times, name: Self.packFile, userID: userID)
    }

    nonisolated private static func name(_ id: UUID) -> String { filePrefix + id.uuidString.lowercased() }
}
