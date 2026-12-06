import MapKit
import Observation
import SwiftUI

extension PlaceMapItem {
    /// Each place appears once, in its most advanced state.
    static func items(been: [ExperienceSummary], planned: [ExperienceSummary], wishlist: [ExperienceSummary]) -> [PlaceMapItem] {
        var items: [UUID: PlaceMapItem] = [:]
        for place in wishlist { items[place.id] = PlaceMapItem(experience: place, state: .wishlist) }
        for place in planned { items[place.id] = PlaceMapItem(experience: place, state: .planned) }
        for place in been { items[place.id] = PlaceMapItem(experience: place, state: .visited) }
        return items.values.sorted { $0.experience.name < $1.experience.name }
    }
}

/// Your places in one country.
struct MyPlacesCountry: Identifiable, Hashable {
    let code: String
    let name: String
    let items: [PlaceMapItem]

    var id: String { code }
    var title: String { CountryTitle.text(name: name, code: code) }
    var coverURL: URL? { items.compactMap(\.experience.photoURL).first }

    func count(_ state: PlaceState) -> Int { items.filter { $0.state == state }.count }

    /// Countries you've been to most first, then planned, then wishlist.
    static func countries(_ items: [PlaceMapItem]) -> [MyPlacesCountry] {
        Dictionary(grouping: items.filter { $0.experience.countryCode != nil }) { $0.experience.countryCode?.uppercased() ?? "" }
            .map { code, items in
                MyPlacesCountry(code: code, name: items.compactMap(\.experience.countryName).first ?? code, items: items)
            }
            .sorted {
                let left = ($0.count(.visited), $0.count(.planned), $0.count(.wishlist)), right = ($1.count(.visited), $1.count(.planned), $1.count(.wishlist))
                return left != right ? left > right : $0.name < $1.name
            }
    }
}

@MainActor
@Observable
final class MyPlacesModel {
    private(set) var pins: [PlaceMapItem] = []
    private(set) var countries: [MyPlacesCountry] = []
    private(set) var trips: [TripSummary] = []
    private(set) var tripDetails: [UUID: TripDetail] = [:]
    private(set) var homeCities: [Destination] = []
    /// Cities on your wishlist, saved as a whole.
    private(set) var savedCities: [Destination] = []
    /// Whole countries (ISO codes) and states on your wishlist.
    private(set) var savedCountries: [String] = []
    private(set) var savedRegions: [SavedRegion] = []
    private(set) var passport: [PassportCountry] = []
    private(set) var lists: [PlaceList] = []
    private(set) var timeline: [TimelineEntry] = []
    private(set) var scores: [UUID: Score] = [:]
    private(set) var hasLoaded = false
    private(set) var error: String?
    private let services: AppServices
    private let ownerID: UUID
    /// Your own places load everything; someone else's just what they've been to and saved, and their homes.
    private let isSelf: Bool
    var ownerIDValue: UUID { ownerID }

    /// `restoringSaved: false` leaves last time's copy for `restoreSaved()`, which reads it off the main thread.
    init(services: AppServices, ownerID: UUID, isSelf: Bool = true, restoringSaved: Bool = true) {
        self.services = services
        self.ownerID = ownerID
        self.isSelf = isSelf
        // Your own places open on what they showed last time, while fresh ones load.
        if isSelf, restoringSaved, let kept = services.storage.read(MyPlacesSnapshot.self, name: Self.savedName, userID: ownerID) {
            show(kept)
            Log.action("myplaces.opened_from_saved")
        }
    }

    /// Shows last time's copy, read off the main thread (the Profile tab, built behind Discover at launch).
    func restoreSaved() async {
        guard isSelf, !hasLoaded else { return }
        let span = Log.span("myplaces.read_saved")
        let kept = await services.storage.readInBackground(MyPlacesSnapshot.self, name: Self.savedName, userID: ownerID)
        span.end(["found": kept == nil ? "false" : "true"])
        guard let kept, !hasLoaded else { return }
        show(kept)
        Log.action("myplaces.opened_from_saved")
    }

    /// Where your own places are kept on the phone (account storage, so signing out removes them).
    private static let savedName = "my-places"

    /// Saved places you haven't planned or been to, away from your home cities.
    var travelWishlist: [PlaceMapItem] {
        pins.filter { $0.state == .wishlist && !CityMatch.isHome($0.experience, homes: homeCities) }
    }

    func load() async {
        guard isSelf else { await loadOther(); return }
        do {
            async let been = services.lists.been(ownerID: ownerID)
            async let wishlist = services.lists.want(ownerID: ownerID)
            async let summaries = services.plans.myTrips()
            let (beenEntries, wishlistEntries, trips) = try await (been, wishlist, summaries)
            // Every trip's details in one request.
            let details = await services.plans.trips(ids: trips.map(\.id))
            let snapshot = MyPlacesSnapshot(
                been: beenEntries, wishlist: wishlistEntries, trips: trips, details: details,
                homeCities: HomeCities.distinct((try? await services.plans.homeCities()) ?? homeCities),
                savedCities: (try? await services.plans.savedCities()) ?? savedCities,
                savedCountries: (try? await services.plans.savedCountries()) ?? savedCountries,
                savedRegions: (try? await services.plans.savedRegionList()) ?? savedRegions,
                passport: (try? await services.plans.passport(ownerID: ownerID)) ?? passport,
                lists: (try? await services.plans.myLists()) ?? lists)
            show(snapshot)
            services.storage.writeInBackground(snapshot, name: Self.savedName, userID: ownerID)
            let planned = details.values.flatMap { $0.places.filter(\.isPlanned).map(\.experience) }
            error = nil
            // Saved places with no photo yet ask Google in the background, then refresh once.
            let missing = wishlistEntries.filter { $0.experience.photoURL == nil }.map(\.id)
            if !missing.isEmpty, await services.plans.refreshGoogleDetails(experienceIDs: Array(missing.prefix(20))),
               let refreshed = try? await services.lists.want(ownerID: ownerID) {
                pins = PlaceMapItem.items(been: beenEntries.map(\.experience), planned: planned, wishlist: refreshed.map(\.experience))
                countries = MyPlacesCountry.countries(pins)
            }
        } catch {
            self.error = error.roamMessage
        }
    }

    /// Everything your places screens show, from one load (or the copy kept from last time).
    private func show(_ snapshot: MyPlacesSnapshot) {
        let planned = snapshot.details.values.flatMap { $0.places.filter(\.isPlanned).map(\.experience) }
        homeCities = snapshot.homeCities
        savedCities = snapshot.savedCities
        savedCountries = snapshot.savedCountries
        savedRegions = snapshot.savedRegions
        passport = snapshot.passport
        lists = snapshot.lists
        trips = snapshot.trips
        tripDetails = snapshot.details
        pins = PlaceMapItem.items(been: snapshot.been.map(\.experience), planned: planned, wishlist: snapshot.wishlist.map(\.experience))
        countries = MyPlacesCountry.countries(pins)
        scores = Dictionary(snapshot.been.compactMap { entry in entry.ownerScore.map { (entry.id, $0) } }, uniquingKeysWith: { first, _ in first })
        timeline = MyTimeline.past(been: snapshot.been, trips: snapshot.trips, details: snapshot.details, homes: snapshot.homeCities,
                                   today: MyTimeline.today())
        hasLoaded = true
    }

    /// Someone else's globe: the places of theirs you can see, and their homes from their passport.
    private func loadOther() async {
        do {
            async let been = services.lists.been(ownerID: ownerID)
            async let wishlist = services.lists.want(ownerID: ownerID)
            async let stamps = services.plans.passport(ownerID: ownerID)
            let (beenEntries, wishlistEntries) = try await (been, wishlist)
            passport = (try? await stamps) ?? passport
            homeCities = HomeCities.distinct(passport.flatMap(\.cities).filter(\.isHome).map(\.city))
            pins = PlaceMapItem.items(been: beenEntries.map(\.experience), planned: [], wishlist: wishlistEntries.map(\.experience))
            countries = MyPlacesCountry.countries(pins)
            hasLoaded = true
            error = nil
        } catch {
            self.error = error.roamMessage
        }
    }

    func setHome(_ city: Destination, present: Bool) async {
        if present {
            _ = try? await services.plans.setHomeCity(city, present: true)
        } else {
            // The same city can be stored under more than one region spelling; drop them all.
            for stored in ((try? await services.plans.homeCities()) ?? []) where stored.countryCode == city.countryCode && GeographyKey.normalize(stored.name) == GeographyKey.normalize(city.name) {
                _ = try? await services.plans.setHomeCity(stored, present: false)
            }
        }
        await load()
    }

    func createList(title: String) async -> PlaceList? {
        guard !title.trimmingCharacters(in: .whitespaces).isEmpty,
              let list = try? await services.plans.saveList(id: nil, title: title, description: "") else { return nil }
        lists.insert(list, at: 0)
        return list
    }

    func markVisited(_ city: Destination) async {
        try? await services.plans.setCityVisited(city, present: true)
        await load()
    }
}

/// A whole country as a destination, framed on its largest landmass so far-flung islands don't widen it.
enum CountryDestination {
    static func make(code: String) -> Destination? {
        guard let main = CountryGeometry.shared.polygons(for: [code]).max(by: { $0.boundingMapRect.width * $0.boundingMapRect.height < $1.boundingMapRect.width * $1.boundingMapRect.height }) else { return nil }
        let region = MKCoordinateRegion(main.boundingMapRect)
        let widest = max(region.span.latitudeDelta, region.span.longitudeDelta * cos(region.center.latitude * .pi / 180))
        let name = CountryName.display(code: code)
        return Destination(name: name, region: nil, countryCode: code, countryName: nil,
                           latitude: region.center.latitude, longitude: region.center.longitude,
                           radiusMeters: min(max(widest * 111_000 / 2, 50_000), 1_500_000))
    }
}

enum HomeCities {
    /// One per city name, preferring the copy that has coordinates.
    static func distinct(_ cities: [Destination]) -> [Destination] {
        cities.sorted { ($0.latitude == 0 && $0.longitude == 0 ? 1 : 0) < ($1.latitude == 0 && $1.longitude == 0 ? 1 : 0) }
            .uniqued { "\($0.countryCode ?? "")|\(GeographyKey.normalize($0.name))" }
            .sorted { first, second in cities.firstIndex(of: first) ?? 0 < cities.firstIndex(of: second) ?? 0 }
    }
}

/// What your own places screens were built from, kept on the phone for next time.
struct MyPlacesSnapshot: Codable, Sendable {
    var been: [ListEntry]
    var wishlist: [ListEntry]
    var trips: [TripSummary]
    var details: [UUID: TripDetail]
    var homeCities: [Destination]
    var savedCities: [Destination]
    var savedCountries: [String]
    var savedRegions: [SavedRegion]
    var passport: [PassportCountry]
    var lists: [PlaceList]
}
