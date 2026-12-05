import Contacts
import CoreLocation
import Foundation
import MapKit

/// Place provider used by every non-fixture build. Results always come from MapKit.
final class MapKitPlaceSearchProvider: PlaceSearchProviding, @unchecked Sendable {
    func searchPlaces(query: String, around destination: Destination?) async throws -> [PlaceCandidate] {
        try await suggest(query: query, around: destination).compactMap(\.place)
    }

    /// Like Apple Maps' search box: Apple's own suggestions first, places and towns in its order (near you first, famous
    /// places anywhere still found), then the other places the full search finds. Around a destination, it leans there.
    func suggest(query: String, around destination: Destination?) async throws -> [PlaceSuggestion] {
        let region = await Self.searchRegion(around: destination)
        async let suggested = suggestions(.everything, query: query, region: region, limit: Self.suggestionLimit)
        let request = MKLocalSearch.Request()
        request.naturalLanguageQuery = query
        request.resultTypes = [.pointOfInterest, .address, .physicalFeature]
        request.region = region
        let found = try await run(MKLocalSearch(request: request))
        // The full search alone still answers if suggestions fail.
        let centre = CLLocation(latitude: region.center.latitude, longitude: region.center.longitude)
        let leansSomewhere = region.span.latitudeDelta < 90
        var results: [PlaceSuggestion] = ((try? await suggested) ?? []).enumerated().compactMap { rank, item in
            guard let candidate = Self.candidate(from: item) else { return nil }
            guard candidate.isLocality else { return .place(candidate) }
            guard let town = Self.destination(from: item) else { return nil }
            // A town far from you only when it's clearly what's meant: Apple ranks it near the top ("paris"), or its whole
            // name is typed. "coffee" shouldn't offer Coffee Springs, Alabama.
            let far = leansSomewhere && CLLocation(latitude: town.latitude, longitude: town.longitude).distance(from: centre) > Self.nearbyTownReach
            let clearMatch = rank < 3 || GeographyKey.normalize(town.name) == GeographyKey.normalize(query)
            return far && !clearMatch ? nil : .town(town)
        }
        // Towns from the full search aren't offered (they'd come out as places to log, as Day Trips): only Apple's
        // suggestions offer towns, where it ranks them.
        results += found.compactMap(Self.candidate(from:)).filter { !$0.isLocality }.map(PlaceSuggestion.place)
        return Self.townsNamedFirst(Self.distinct(results), query: query)
    }

    /// Typing a town's whole name ("kitchener") puts that town first, as Apple Maps does, ahead of its station or airport.
    static func townsNamedFirst(_ results: [PlaceSuggestion], query: String) -> [PlaceSuggestion] {
        let typed = GeographyKey.normalize(query)
        let named: (PlaceSuggestion) -> Bool = { if case .town(let town) = $0 { return GeographyKey.normalize(town.name) == typed }; return false }
        return results.filter(named) + results.filter { !named($0) }
    }

    /// Each place and town once. The suggestions and the full search can name the same place with different IDs, so the
    /// same name within about 150 m counts as the same place too.
    static func distinct(_ results: [PlaceSuggestion]) -> [PlaceSuggestion] {
        var kept: [PlaceSuggestion] = []
        var keptPlaces: [PlaceCandidate] = []
        var ids = Set<String>()
        for result in results {
            switch result {
            case .town(let town):
                if ids.insert("town:\(town.id)").inserted { kept.append(result) }
            case .place(let candidate):
                guard ids.insert(candidate.id).inserted else { continue }
                let name = GeographyKey.normalize(candidate.name)
                let spot = CLLocation(latitude: candidate.latitude, longitude: candidate.longitude)
                let twin = keptPlaces.contains {
                    GeographyKey.normalize($0.name) == name && CLLocation(latitude: $0.latitude, longitude: $0.longitude).distance(from: spot) < 150
                }
                if !twin { kept.append(result); keptPlaces.append(candidate) }
            }
        }
        return kept
    }

    /// How many of Apple's suggestions are looked up per search: about what Apple Maps lists as you type.
    static let suggestionLimit = 12
    /// Towns within this distance of where a search leans always show.
    static let nearbyTownReach: CLLocationDistance = 150_000

    @MainActor private static let locationManager = CLLocationManager()

    /// About 60 km around where you are, when Roam may use your location.
    @MainActor static func nearbyRegion() -> MKCoordinateRegion? {
        let status = locationManager.authorizationStatus
        guard status == .authorizedWhenInUse || status == .authorizedAlways, let location = locationManager.location else { return nil }
        return MKCoordinateRegion(center: location.coordinate, latitudinalMeters: 60_000, longitudinalMeters: 60_000)
    }

    /// Where a search leans: a destination when there is one, else near you, else the whole world (without a region,
    /// results depend on device location and can come back empty).
    @MainActor static func searchRegion(around destination: Destination?) -> MKCoordinateRegion {
        if let destination {
            return MKCoordinateRegion(center: destination.coordinate, latitudinalMeters: destination.radiusMeters * 2,
                                      longitudinalMeters: destination.radiusMeters * 2)
        }
        return nearbyRegion() ?? MKCoordinateRegion(center: CLLocationCoordinate2D(latitude: 20, longitude: 0),
                                                    span: MKCoordinateSpan(latitudeDelta: 140, longitudeDelta: 359))
    }

    private let resolved = ResolvedSuggestions()

    /// Apple's type-ahead suggestions, each looked up to the place it names, in Apple's order.
    private func suggestions(_ kind: SearchCompleter.Kind, query: String, region: MKCoordinateRegion?, limit: Int) async throws -> [MKMapItem] {
        let completer = await SearchCompleter(kind: kind, region: region)
        let completions = try await completer.completions(for: query)
        let wanted = completions.prefix(limit).map { (key: "\(kind.rawValue)|\($0.title)|\($0.subtitle)", completion: $0) }
        return try await withThrowingTaskGroup(of: (Int, MKMapItem?).self) { group in
            for (index, entry) in wanted.enumerated() {
                group.addTask {
                    if let known = await self.resolved.item(for: entry.key) { return (index, known) }
                    let request = MKLocalSearch.Request(completion: entry.completion)
                    if kind == .towns { request.resultTypes = .address }
                    guard let item = (try? await self.run(MKLocalSearch(request: request)))?.first else { return (index, nil) }
                    await self.resolved.store(item, for: entry.key)
                    return (index, item)
                }
            }
            var found: [(Int, MKMapItem)] = []
            for try await (index, item) in group { if let item { found.append((index, item)) } }
            return found.sorted { $0.0 < $1.0 }.map(\.1)
        }
    }

    func searchDestinations(query: String) async throws -> [Destination] {
        let items: [MKMapItem]
        do {
            items = try await suggestions(.towns, query: query, region: await Self.nearbyRegion(), limit: 6)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw RoamError.server("Destination search is unavailable right now.")
        }
        var seen = Set<String>()
        return items.compactMap(Self.destination(from:)).filter { seen.insert($0.id).inserted }
    }

    func searchRegions(query: String) async throws -> [Destination] {
        let request = MKLocalSearch.Request()
        request.naturalLanguageQuery = query
        request.resultTypes = .address
        let response = try await withTaskCancellationHandler {
            try await MKLocalSearch(request: request).start()
        } onCancel: {}
        // A state or province has a country but no town or municipality, and isn't the country itself.
        let regions = response.mapItems.filter { item in
            let placemark = item.placemark
            return item.pointOfInterestCategory == nil && placemark.thoroughfare == nil && placemark.locality == nil
                && placemark.subAdministrativeArea == nil && placemark.country != nil && item.name != placemark.country
        }
        let span = response.boundingRegion.span
        let radius = regions.count == 1 ? min(max(span.latitudeDelta * 111_000 / 2, 50_000), 1_000_000) : 200_000
        return regions.prefix(2).compactMap { item in
            guard let name = item.name else { return nil }
            let placemark = item.placemark
            // The state's own code ("ON"), as places and cities there carry it.
            return Destination(name: name, region: placemark.administrativeArea ?? name, countryCode: placemark.isoCountryCode, countryName: placemark.country,
                               latitude: placemark.coordinate.latitude, longitude: placemark.coordinate.longitude, radiusMeters: radius)
        }
    }

    func pointsOfInterest(in region: MKCoordinateRegion, category: ExperienceCategory?) async throws -> [PlaceCandidate] {
        let request = MKLocalPointsOfInterestRequest(coordinateRegion: region)
        if let category {
            let pois = PlaceCategoryMapper.pointOfInterestCategories(for: category)
            if category == .dayTrips || pois.isEmpty { return [] }
            request.pointOfInterestFilter = MKPointOfInterestFilter(including: pois)
        } else {
            let all = ExperienceCategory.allCases.flatMap(PlaceCategoryMapper.pointOfInterestCategories(for:))
            request.pointOfInterestFilter = MKPointOfInterestFilter(including: all)
        }
        let items = try await run(MKLocalSearch(request: request))
        return items.compactMap(Self.candidate(from:))
    }

    func destination(for coordinate: CLLocationCoordinate2D) async throws -> Destination? {
        let placemarks = try await CLGeocoder().reverseGeocodeLocation(CLLocation(latitude: coordinate.latitude, longitude: coordinate.longitude))
        guard let placemark = placemarks.first, let locality = Self.town(placemark) else { return nil }
        return Destination(name: locality, region: placemark.administrativeArea, countryCode: placemark.isoCountryCode,
                           countryName: placemark.country, latitude: coordinate.latitude, longitude: coordinate.longitude,
                           radiusMeters: 12_000)
    }

    private func run(_ search: MKLocalSearch) async throws -> [MKMapItem] {
        try await withTaskCancellationHandler {
            do {
                return try await search.start().mapItems
            } catch let error as MKError where error.code == .placemarkNotFound {
                return []
            } catch {
                if Task.isCancelled { throw CancellationError() }
                throw RoamError.server("Place search is unavailable right now.")
            }
        } onCancel: {
            search.cancel()
        }
    }

    // MARK: - Mapping

    /// The town a place is in. Mountains and lakes out in the country have no locality, so they take their municipality
    /// ("Lom Municipality" → "Lom") instead.
    static func town(_ placemark: CLPlacemark) -> String? {
        if let locality = placemark.locality { return locality }
        guard var area = placemark.subAdministrativeArea else { return nil }
        for suffix in [" Municipality", " County", " District"] where area.hasSuffix(suffix) { area.removeLast(suffix.count) }
        return area
    }


    static func candidate(from item: MKMapItem) -> PlaceCandidate? {
        let placemark = item.placemark
        let coordinate = placemark.coordinate
        guard CLLocationCoordinate2DIsValid(coordinate), let name = item.name, !name.isEmpty else { return nil }
        let poi = item.pointOfInterestCategory
        let isStreetAddress = placemark.thoroughfare != nil || placemark.subThoroughfare != nil
        // A town only when the result is the town itself (its name is the locality's); an untyped result with some other
        // name is a natural feature, like a mountain ridge or a lake.
        let isLocality = poi == nil && !isStreetAddress && [placemark.locality, placemark.subAdministrativeArea, town(placemark)].contains { $0 == name }
        // A country, state or province is no place to log either, and not a mountain. Apple gives them a country but no
        // town or municipality (Ontario's state reads "ON"); huge features like Lake Superior or Everest have no country.
        let isRegion = poi == nil && !isStreetAddress && !isLocality
            && ([placemark.country, placemark.administrativeArea].contains { $0 == name }
                || (placemark.locality == nil && placemark.subAdministrativeArea == nil && placemark.country != nil))
        let isFeature = poi == nil && !isStreetAddress && !isLocality
        // Plain street addresses and regions are not experiences; MapKit POIs, physical features and localities are.
        if poi == nil && isStreetAddress || isRegion { return nil }
        return PlaceCandidate(
            provider: .mapkit,
            providerPlaceID: item.identifier?.rawValue,
            name: name,
            address: formattedAddress(placemark),
            locality: isLocality ? name : town(placemark),
            region: placemark.administrativeArea,
            countryCode: placemark.isoCountryCode,
            countryName: placemark.country,
            latitude: coordinate.latitude,
            longitude: coordinate.longitude,
            phone: item.phoneNumber,
            website: item.url,
            providerCategory: poi?.rawValue,
            timeZoneIdentifier: item.timeZone?.identifier,
            isLocality: isLocality,
            suggestedCategory: isFeature ? .outdoors : PlaceCategoryMapper.suggestedCategory(for: poi, isLocality: isLocality)
        )
    }

    static func destination(from item: MKMapItem) -> Destination? {
        let placemark = item.placemark
        guard let locality = placemark.locality ?? (placemark.thoroughfare == nil ? item.name : nil) else { return nil }
        guard placemark.thoroughfare == nil else { return nil }
        return Destination(name: locality, region: placemark.administrativeArea, countryCode: placemark.isoCountryCode,
                           countryName: placemark.country, latitude: placemark.coordinate.latitude,
                           longitude: placemark.coordinate.longitude, radiusMeters: 15_000)
    }

    static func formattedAddress(_ placemark: MKPlacemark) -> String? {
        if let postal = placemark.postalAddress {
            let lines = CNPostalAddressFormatter.string(from: postal, style: .mailingAddress)
                .split(whereSeparator: \.isNewline).map(String.init)
            let joined = lines.joined(separator: ", ")
            return joined.isEmpty ? nil : joined
        }
        let parts = [placemark.subThoroughfare, placemark.thoroughfare, placemark.locality, placemark.administrativeArea,
                     placemark.postalCode, placemark.country].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: ", ")
    }
}
