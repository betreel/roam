import Foundation
import MapKit

/// Keeps the places you can reach without searching on the phone, so their pages open offline: places on trips coming
/// up or underway first, then your wishlist, your places, the Friends feed and what's been sent to you. It reads the
/// lists the app already saved (Profile, Friends, Discover) and fetches those places' pages in batches.
///
/// Runs on Wi-Fi at most every six hours. On mobile data it only fetches trip places, at most hourly. Nothing to tap.
@MainActor
final class OfflinePack {
    static let fullInterval: TimeInterval = 6 * 3_600
    static let tripInterval: TimeInterval = 3_600
    static let batchSize = 100

    private let services: AppServices
    private var running = false

    init(services: AppServices) {
        self.services = services
    }

    /// The places to keep, most important first, without repeats. `tripsOnly` keeps just upcoming and current trips'.
    nonisolated static func placeIDs(myPlaces: MyPlacesSnapshot?, feed: [ActivityItem]?, discover: DiscoverSnapshot?,
                                     tripsOnly: Bool) -> [UUID] {
        var seen = Set<UUID>()
        var ordered: [UUID] = []
        func add(_ id: UUID) { if seen.insert(id).inserted { ordered.append(id) } }

        let soon: Set<TripStatus> = [.ongoing, .upcoming]
        let trips = (myPlaces?.trips ?? []).filter { soon.contains($0.status) }
            .sorted { ($0.status == .ongoing ? 0 : 1, $0.startDate?.description ?? "~") < ($1.status == .ongoing ? 0 : 1, $1.startDate?.description ?? "~") }
        for trip in trips { myPlaces?.details[trip.id]?.places.forEach { add($0.experience.id) } }
        if tripsOnly { return ordered }

        myPlaces?.wishlist.forEach { add($0.experience.id) }
        myPlaces?.been.forEach { add($0.experience.id) }
        feed?.forEach { add($0.experience.id) }
        discover?.picks.forEach { if let id = $0.experience?.id { add(id) } }
        // Planning trips last: their dates aren't set yet.
        for trip in myPlaces?.trips ?? [] where trip.status == .planning { myPlaces?.details[trip.id]?.places.forEach { add($0.experience.id) } }
        return ordered
    }

    /// Fetches what's due, if anything. Safe to call often: it checks the connection and when it last ran.
    func refreshIfDue(connection: ConnectionMonitor, now: Date = .now) async {
        guard !running, connection.isOnline, let userID = services.offline.userID, !services.isFixture else { return }
        let times = services.offline.packTimes
        let fullDue = !connection.isExpensive && times.lastFull.map { now.timeIntervalSince($0) >= Self.fullInterval } ?? true
        let tripsDue = times.lastTrips.map { now.timeIntervalSince($0) >= Self.tripInterval } ?? true
        guard fullDue || tripsDue else { return }

        running = true
        defer { running = false }
        let storage = services.storage
        let tripsOnly = !fullDue
        // Reading the saved lists can take a moment (Profile's has every trip), so it's done off the main thread.
        let ids = await Task.detached(priority: .utility) {
            Self.placeIDs(myPlaces: storage.read(MyPlacesSnapshot.self, name: "my-places", userID: userID),
                          feed: storage.read([ActivityItem].self, name: "friends-feed", userID: userID),
                          discover: storage.read(DiscoverSnapshot.self, name: "discover", userID: userID),
                          tripsOnly: tripsOnly)
        }.value
        let span = Log.span("offline.pack", ["places": String(ids.count), "full": fullDue ? "yes" : "no"])
        var kept = 0
        var spots: [OfflineMaps.Spot] = []
        for start in stride(from: 0, to: ids.count, by: Self.batchSize) {
            guard services.offline.userID == userID, connection.isOnline else { break }
            let chunk = Array(ids[start..<min(start + Self.batchSize, ids.count)])
            do {
                let details = try await services.experiences.details(experienceIDs: chunk)
                await services.offline.keep(details)
                kept += details.count
                spots += details.map { OfflineMaps.Spot(coordinate: $0.summary.coordinate, symbol: $0.summary.iconName) }
            } catch {
                Log.error("offline.pack", error)
                span.end(["kept": String(kept), "result": "failed"])
                return
            }
        }
        guard services.offline.userID == userID else { return }
        services.offline.markPacked(full: fullDue, at: now)
        span.end(["kept": String(kept)])
        // Then their map pictures, light and dark, one at a time (MapKit draws them off the main thread).
        await services.offlineMaps.render(spots)
    }
}
