import XCTest
@testable import Roam

/// Which places the offline pack keeps, and in what order: trips underway and coming up first (the only ones fetched on
/// mobile data), then wishlist, your places, the Friends feed, what's been sent to you, and undated trips last.
final class OfflinePackTests: XCTestCase {
    private let me = MemberSummary(id: UUID(), handle: "me", displayName: "Me", avatarPath: nil)

    private func place(_ name: String) -> ExperienceSummary {
        ExperienceSummary(id: UUID(), placeID: UUID(), name: name, category: .foodDrink, locality: "Lisbon", region: "Lisboa",
                          countryCode: "PT", countryName: "Portugal", latitude: 38.7, longitude: -9.1, providerPlaceID: nil,
                          followingScore: nil, followingCount: 0, viewer: .none)
    }

    private func entry(_ experience: ExperienceSummary) -> ListEntry {
        ListEntry(experience: experience, ownerCategory: nil, ownerSentiment: nil, ownerScore: nil, ownerRank: nil,
                  ownerFirstRatedAt: nil, isRanked: false, latestVisitDate: nil, latestVisitAt: nil, savedAt: nil,
                  viewerSavedAt: nil, cityKey: nil, cityName: nil)
    }

    private func trip(_ status: TripStatus, start: String?, places: [ExperienceSummary]) -> TripDetail {
        let summary = TripSummary(id: UUID(), owner: me, name: "\(status)", description: "",
                                  startDate: start.flatMap(LocalDate.init(isoString:)), endDate: nil, status: status, isOwn: true,
                                  plannedCount: places.count, visitedCount: 0, stops: [])
        return TripDetail(summary: summary, places: places.map { TripPlace(experience: $0, stop: "", isPlanned: true, isVisited: false) })
    }

    private func snapshot(trips: [TripDetail], wishlist: [ExperienceSummary] = [], been: [ExperienceSummary] = []) -> MyPlacesSnapshot {
        MyPlacesSnapshot(been: been.map(entry), wishlist: wishlist.map(entry), trips: trips.map(\.summary),
                         details: Dictionary(uniqueKeysWithValues: trips.map { ($0.summary.id, $0) }), homeCities: [],
                         savedCities: [], savedCountries: [], savedRegions: [], passport: [], lists: [])
    }

    func testTripsComeFirstWithTheOneUnderwayAheadOfLaterOnes() {
        let later = place("Later trip"), sooner = place("Sooner trip"), now = place("Underway"), saved = place("Wishlist")
        let trips = [trip(.upcoming, start: "2027-03-01", places: [later]), trip(.ongoing, start: "2026-12-01", places: [now]),
                     trip(.upcoming, start: "2027-01-10", places: [sooner])]
        let ids = OfflinePack.placeIDs(myPlaces: snapshot(trips: trips, wishlist: [saved]), feed: nil, discover: nil, tripsOnly: false)
        XCTAssertEqual(ids, [now.id, sooner.id, later.id, saved.id])
    }

    func testMobileDataKeepsOnlyTripsUnderwayOrComingUp() {
        let upcoming = place("Upcoming"), past = place("Past"), planning = place("Undated"), saved = place("Wishlist")
        let trips = [trip(.upcoming, start: "2027-01-10", places: [upcoming]), trip(.past, start: "2025-01-01", places: [past]),
                     trip(.planning, start: nil, places: [planning])]
        let ids = OfflinePack.placeIDs(myPlaces: snapshot(trips: trips, wishlist: [saved]), feed: nil, discover: nil, tripsOnly: true)
        XCTAssertEqual(ids, [upcoming.id])
    }

    func testEachPlaceIsKeptOnceAndUndatedTripsComeLast() {
        let shared = place("On a trip and wishlisted"), been = place("Been"), planning = place("Undated trip")
        let trips = [trip(.upcoming, start: "2027-01-10", places: [shared]), trip(.planning, start: nil, places: [planning, been])]
        let ids = OfflinePack.placeIDs(myPlaces: snapshot(trips: trips, wishlist: [shared], been: [been]), feed: nil, discover: nil,
                                       tripsOnly: false)
        XCTAssertEqual(ids, [shared.id, been.id, planning.id])
    }
}
