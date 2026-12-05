import MapKit
import SwiftUI

/// Someone's home cities, each opening its city page. On your own profile a long press removes one.
struct HomeCitiesCard: View {
    let homes: [Destination]
    /// Whose homes these are, when they're someone else's: their spots show on the city page.
    var ownerID: UUID?
    var onRemove: ((Destination) -> Void)?

    @Environment(AppRouter.self) private var router

    var body: some View {
        // No prompt to set a home here; it's set from a city's page.
        if !homes.isEmpty {
            // The same rows as everywhere else: the city's photo with a black house mark, its name, the same lines.
            VStack(spacing: 0) {
                ForEach(homes) { city in
                    CityRow(city: city, mark: StatusMark.home) {
                        router.push(.city(city, ownerID: ownerID))
                    }
                    .contextMenu {
                        if let onRemove { Button("Remove home city", role: .destructive) { onRemove(city) } }
                    }
                    .accessibilityIdentifier("home-city-\(city.name)")
                    if city.id != homes.last?.id { RowSeparator() }
                }
            }
            .roamCard(padding: Theme.Spacing.m)
        }
    }
}

/// Past trips, newest first, one row each with the green been mark: all one card, and nothing when there are none.
struct PastTripsCard: View {
    let trips: [TripSummary]
    var details: [UUID: TripDetail] = [:]

    private var past: [TripSummary] {
        let today = MyTimeline.today()
        return trips.filter { $0.phase(today: today) == .past }.sorted { a, b in
            guard let first = a.endDate ?? a.startDate else { return false }
            guard let second = b.endDate ?? b.startDate else { return true }
            return first > second
        }
    }

    var body: some View {
        let trips = past
        if !trips.isEmpty {
            VStack(spacing: 0) {
                ForEach(trips) { trip in
                    TripRow(trip: trip, cover: details[trip.id]?.places.first?.experience,
                            subtitle: MyTimeline.range(trip.startDate, trip.endDate) ?? "", state: .visited)
                    if trip.id != trips.last?.id { RowSeparator() }
                }
            }
            .roamCard(padding: Theme.Spacing.m)
        }
    }
}

/// Upcoming trips, soonest first, one row each, with + New trip as the last row: all one card.
struct UpcomingTripsCard: View {
    let trips: [TripSummary]
    var details: [UUID: TripDetail] = [:]
    var onNewTrip: () -> Void

    private var upcoming: [TripSummary] {
        let today = MyTimeline.today()
        // Every trip has dates, so none should be missing one.
        return trips.filter { $0.phase(today: today) != .past }.sorted { a, b in
            guard let first = a.startDate else { return false }
            guard let second = b.startDate else { return true }
            return first < second
        }
    }

    var body: some View {
        let trips = upcoming
        if trips.isEmpty {
            // No trips ahead: just the button.
            newTripButton
        } else {
            // The same trip rows as a country's page, then + New trip across the bottom of the card.
            VStack(spacing: 0) {
                ForEach(trips) { trip in
                    TripRow(trip: trip, cover: details[trip.id]?.places.first?.experience,
                            subtitle: MyTimeline.range(trip.startDate, trip.endDate) ?? "")
                    // Lines only between trips; the button below needs none.
                    if trip.id != trips.last?.id { RowSeparator() }
                }
                newTripButton.padding(.top, Theme.Spacing.s)
            }
            .roamCard(padding: Theme.Spacing.m)
        }
    }

    /// A light blue bubble the full width, its label in the middle.
    private var newTripButton: some View {
        Button(action: onNewTrip) {
            Label("New trip", systemImage: "plus")
                .font(.headline)
                .foregroundStyle(PlaceState.planned.markerColor)
                .frame(maxWidth: .infinity)
                .frame(height: 44)
                .background(Capsule().fill(PlaceState.planned.markerColor.opacity(0.15)))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .tapID("upcoming-new-trip")
    }
}

/// Your trips: invitations waiting for you, then upcoming trips (with + New trip), then past ones.
struct TripsView: View {
    @Environment(AppServices.self) private var services
    @Environment(SessionStore.self) private var session
    @Environment(LibraryStore.self) private var library
    @State private var trips: LoadPhase<[TripSummary]> = .idle
    @State private var details: [UUID: TripDetail] = [:]
    @State private var creating = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                TripInvitationsCard()
                switch trips {
                case .idle, .loading: SkeletonList(rows: 3)
                case .failed(let message): InlineRetryView(message: message) { Task { await load() } }
                case .loaded(let value):
                    section("Upcoming") { UpcomingTripsCard(trips: value, details: details, onNewTrip: { creating = true }) }
                    let today = MyTimeline.today()
                    if value.contains(where: { $0.phase(today: today) == .past }) {
                        section("Past") { PastTripsCard(trips: value, details: details) }.padding(.top, Theme.Spacing.xl)
                    }
                }
            }
            .padding(Theme.Spacing.l)
        }
        .contentMargins(.bottom, RoamTabBar.reservedHeight, for: .scrollContent)
        .background(Roam.paper)
        .navigationTitle("Trips")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $creating) {
            TripEditorSheet(draft: TripDraft()) { _ in Task { await load() } }.presentationBackground(Roam.paper)
        }
        .task { await load() }
        .refreshable { await load() }
        .onChange(of: library.revision) { _, _ in Task { await load() } }
        .screenIdentifier("trips")
    }

    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.s) {
            Text(title).font(.roamTitle(.title3)).accessibilityAddTraits(.isHeader)
            content()
        }
    }

    private func load() async {
        let span = Log.span("load.trips"); defer { span.end() }
        if trips.value == nil { trips = .loading }
        do {
            let loaded = try await services.plans.myTrips()
            var found: [UUID: TripDetail] = [:]
            for trip in loaded { found[trip.id] = try? await services.plans.trip(id: trip.id) }
            details = found
            trips = .loaded(loaded)
        } catch {
            if trips.value == nil { trips = .failed(session.handle(error)) }
        }
    }
}

// MARK: - Wishlist

/// Your wishlist, opened from Lists: the countries you've saved places, cities, states or the whole of, as photo cards.
struct WishlistView: View {
    @Environment(AppServices.self) private var services
    @Environment(SessionStore.self) private var session
    @Environment(LibraryStore.self) private var library
    @State private var model: MyPlacesModel?

    var body: some View {
        ScrollView {
            Group {
                if let model, model.hasLoaded {
                    WishlistCountries(model: model)
                } else if let error = model?.error {
                    InlineRetryView(message: error) { Task { await model?.load() } }
                } else {
                    SkeletonList(rows: 3)
                }
            }
            .padding(Theme.Spacing.l)
        }
        .contentMargins(.bottom, RoamTabBar.reservedHeight, for: .scrollContent)
        .background(Roam.paper)
        .navigationTitle("Wishlist")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            if model == nil, let me = session.userID { model = MyPlacesModel(services: services, ownerID: me, isSelf: true) }
            await model?.load()
        }
        .refreshable { await model?.load() }
        .onChange(of: library.revision) { _, _ in Task { await model?.load() } }
        .screenIdentifier("wishlist")
    }
}

/// The wishlist's countries, one photo card each (a two-across grid from ten); each opens its country page.
private struct WishlistCountries: View {
    let model: MyPlacesModel

    @Environment(AppRouter.self) private var router

    /// A country on Saved: one with saved cities or places in it, or one you've wishlisted as a whole (or a state of).
    private enum SavedCountry: Identifiable {
        case group(PlaceGroups.Country, regions: [SavedRegion])
        case whole(code: String, regions: [SavedRegion])

        var id: String {
            switch self {
            case .group(let country, _): return country.code.uppercased()
            case .whole(let code, _): return code
            }
        }
    }

    var body: some View {
        // Saved places, whole saved cities and states, and whole saved countries, by country.
        let groups = PlaceGroups(model.travelWishlist, extraCities: model.savedCities).countries
        let groupCodes = Set(groups.map { $0.code.uppercased() })
        let regions = Dictionary(grouping: model.savedRegions) { $0.countryCode.uppercased() }
        let wholes = (model.savedCountries.map { $0.uppercased() } + model.savedRegions.map { $0.countryCode.uppercased() })
            .uniqued().filter { !groupCodes.contains($0) }
        let countries: [SavedCountry] = groups.map { .group($0, regions: regions[$0.code.uppercased()] ?? []) }
            + wholes.map { .whole(code: $0, regions: regions[$0] ?? []) }
        VStack(alignment: .leading, spacing: Theme.Spacing.xl) {
            if countries.isEmpty {
                Text("Save places you want to go. When you're ready, plan a trip from them.").font(.subheadline).foregroundStyle(Roam.inkMuted)
            } else {
                CountryCards(count: countries.count) {
                    ForEach(countries) { country in
                        if countries.count < CountryCardsLayout.gridFrom {
                            Button { router.push(.country(country.id)) } label: { card(country) }
                                .buttonStyle(.plain)
                                .tapID("wishlist-country-\(country.id)")
                        } else {
                            switch country {
                            case .group(let group, _): tile(group)
                            case .whole(let code, _): wholeTile(code)
                            }
                        }
                    }
                }
            }
        }
    }

    private func card(_ country: SavedCountry) -> some View {
        switch country {
        case .group(let group, let regions):
            return CountryCoverCard(code: group.code, title: group.title, subtitle: savedLine(group, regions: regions),
                                    fallbackURL: group.cities.flatMap(\.items).lazy.compactMap(\.experience.photoURL).first)
        case .whole(let code, let regions):
            // Wishlisted as a whole, or a state of it ("Ontario").
            return CountryCoverCard(code: code, title: CountryTitle.text(name: nil, code: code),
                                    subtitle: regions.isEmpty ? "Whole country" : regions.map(\.name).joined(separator: ", "))
        }
    }

    /// "2 cities · 5 places" saved there, and any states saved whole.
    private func savedLine(_ country: PlaceGroups.Country, regions: [SavedRegion] = []) -> String {
        let places = country.cities.flatMap(\.items).count
        let cities = country.cities.count
        return ([cities > 0 ? (cities == 1 ? "1 city" : "\(cities) cities") : nil,
                 places > 0 ? (places == 1 ? "1 place" : "\(places) places") : nil] + regions.map { Optional($0.name) })
            .compactMap { $0 }.joined(separator: " · ")
    }

    /// A country saved as a whole, as a grid tile.
    private func wholeTile(_ code: String) -> some View {
        Button { router.push(.country(code)) } label: {
            ZStack(alignment: .bottomLeading) {
                AreaPhoto(name: CountryName.display(code: code), countryCode: code, coordinate: CLLocationCoordinate2D(),
                          symbol: "bookmark", height: 150)
                LinearGradient(colors: [.clear, .black.opacity(0.6)], startPoint: .center, endPoint: .bottom)
                    .allowsHitTesting(false)
                Text(CountryTitle.text(name: nil, code: code)).font(.headline).foregroundStyle(.white).lineLimit(1)
                    .padding(Theme.Spacing.m)
            }
            .clipShape(RoundedRectangle(cornerRadius: Theme.cornerRadius, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .tapID("wishlist-country-\(code)")
    }

    private func tile(_ country: PlaceGroups.Country) -> some View {
        let cover = country.cities.flatMap(\.items).first { $0.experience.photoURL != nil }?.experience ?? country.cities.first?.items.first?.experience
        // A city you've saved there pictures the tile when you've saved no places.
        let savedCity = model.savedCities.first { $0.countryCode?.uppercased() == country.code.uppercased() && $0.name == country.cities.first?.name }
        return Button {
            router.push(.country(country.code))
        } label: {
            ZStack(alignment: .bottomLeading) {
                // The country's own Google photo, the same one its page leads with.
                let anchor = country.cities.first?.items.first?.experience
                AreaPhoto(name: country.title, countryCode: country.code,
                          coordinate: anchor?.coordinate ?? savedCity?.coordinate ?? CLLocationCoordinate2D(), fallbackURL: cover?.photoURL,
                          symbol: "bookmark", height: 150)
                LinearGradient(colors: [.clear, .black.opacity(0.6)], startPoint: .center, endPoint: .bottom)
                    .allowsHitTesting(false)
                VStack(alignment: .leading, spacing: 0) {
                    Text(country.title).font(.headline).foregroundStyle(.white).lineLimit(1)
                }
                .padding(Theme.Spacing.m)
            }
            .clipShape(RoundedRectangle(cornerRadius: Theme.cornerRadius, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .tapID("wishlist-country-\(country.code)")
    }
}



enum CountryCardsLayout {
    /// From this many countries, they go two across in a grid of smaller tiles.
    static let gridFrom = 10
}

/// Countries on My Places: big photo cards, one under another, up to nine; from ten, a two-across grid.
struct CountryCards<Content: View>: View {
    let count: Int
    @ViewBuilder var content: () -> Content

    var body: some View {
        if count < CountryCardsLayout.gridFrom {
            LazyVStack(spacing: Theme.Spacing.l) { content() }
        } else {
            LazyVGrid(columns: [GridItem(.flexible(), spacing: Theme.Spacing.m), GridItem(.flexible(), spacing: Theme.Spacing.m)],
                      spacing: Theme.Spacing.m) { content() }
        }
    }
}

/// A big card like an upcoming trip's: the photo edge to edge, darkening at the bottom under the name and a line in white.
struct HeroPhotoCard: View {
    /// A photo stored on Roam (from a visit), else one at a URL.
    var path: String?
    var url: URL?
    let title: String
    var subtitle = ""
    var symbol = "globe"
    var location: CLLocationCoordinate2D?
    /// Zero when it sits at the top of a bigger card that rounds the corners itself.
    var cornerRadius: CGFloat = Theme.cornerRadius
    /// Its photo is still being looked up: a plain tile meanwhile, not the map.
    var pending = false

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            PlacePhotoView(path: path, url: url, label: "Photo of \(title)", placeholderSymbol: symbol, height: 210, showsCredit: false,
                           cornerRadius: 0, location: location, pending: pending)
            LinearGradient(colors: [.clear, .black.opacity(0.65)], startPoint: .center, endPoint: .bottom)
                .allowsHitTesting(false)
            VStack(alignment: .leading, spacing: -3) {
                Text(title).font(.roamTitle()).foregroundStyle(.white).lineLimit(1)
                if !subtitle.isEmpty {
                    Text(subtitle).font(.subheadline).foregroundStyle(.white.opacity(0.85)).lineLimit(1)
                }
            }
            .padding(Theme.Spacing.l)
        }
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

/// A city as a big card, like an upcoming trip's, led by its Google photo.
struct CityHeroCard: View {
    let city: Destination
    var subtitle: String?
    var cornerRadius: CGFloat = Theme.cornerRadius

    @Environment(AppServices.self) private var services
    @State private var photo: AreaPhotos.Photo?
    @State private var looked = false

    var body: some View {
        HeroPhotoCard(url: photo?.url, title: city.name, subtitle: subtitle ?? city.subtitle, symbol: "signpost.right.and.left",
                      location: city.coordinate, cornerRadius: cornerRadius, pending: !looked)
            .task(id: city.id) {
                photo = await AreaPhotos.city(services, name: city.name, region: city.region, country: city.countryName, coordinate: city.coordinate)
                looked = true
            }
    }
}

/// A country as a big card, like an upcoming trip's, led by its Google photo.
struct CountryCoverCard: View {
    let code: String
    let title: String
    var subtitle = ""
    var fallbackURL: URL?
    var cornerRadius: CGFloat = Theme.cornerRadius

    @Environment(AppServices.self) private var services
    @State private var photo: AreaPhotos.Photo?
    @State private var looked = false

    var body: some View {
        HeroPhotoCard(url: photo?.url ?? (looked ? fallbackURL : nil), title: title, subtitle: subtitle, cornerRadius: cornerRadius,
                      pending: !looked)
            .task(id: code) {
                photo = await AreaPhotos.country(services, code: code)
                looked = true
            }
    }
}

/// The trips you and a friend are both on (either of you owning it, the other an accepted member), from their profile:
/// upcoming first, then past.
struct TripsWithView: View {
    let friendID: UUID
    let name: String

    @Environment(AppServices.self) private var services
    @Environment(SessionStore.self) private var session
    @State private var trips: LoadPhase<[TripSummary]> = .idle
    @State private var details: [UUID: TripDetail] = [:]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.Spacing.xl) {
                switch trips {
                case .idle, .loading: SkeletonList(rows: 3)
                case .failed(let message): InlineRetryView(message: message) { Task { await load() } }
                case .loaded(let value):
                    let today = MyTimeline.today()
                    let upcoming = value.filter { $0.phase(today: today) != .past }
                    if value.isEmpty {
                        Text("You and \(name) aren't on any trips together yet.").font(.subheadline).foregroundStyle(Roam.inkMuted)
                    }
                    if !upcoming.isEmpty {
                        section("Upcoming") {
                            VStack(spacing: 0) {
                                ForEach(upcoming) { trip in
                                    TripRow(trip: trip, cover: details[trip.id]?.places.first?.experience,
                                            subtitle: MyTimeline.range(trip.startDate, trip.endDate) ?? "")
                                    if trip.id != upcoming.last?.id { RowSeparator() }
                                }
                            }
                            .roamCard(padding: Theme.Spacing.m)
                        }
                    }
                    if value.contains(where: { $0.phase(today: today) == .past }) {
                        section("Past") { PastTripsCard(trips: value, details: details) }
                    }
                }
            }
            .padding(Theme.Spacing.l)
        }
        .contentMargins(.bottom, RoamTabBar.reservedHeight, for: .scrollContent)
        .background(Roam.paper)
        .navigationTitle("Trips with \(name)")
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
        .refreshable { await load() }
        .screenIdentifier("trips-with")
    }

    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.s) {
            Text(title).font(.roamTitle(.title3)).accessibilityAddTraits(.isHeader)
            content()
        }
    }

    private func load() async {
        if trips.value == nil { trips = .loading }
        do {
            let mine = try await services.plans.myTrips()
            var found: [UUID: TripDetail] = [:]
            for trip in mine { found[trip.id] = try? await services.plans.trip(id: trip.id) }
            details = found
            trips = .loaded(mine.filter { trip in
                trip.owner.id == friendID || (found[trip.id]?.members.contains { $0.member.id == friendID && $0.accepted } ?? false)
            })
        } catch {
            if trips.value == nil { trips = .failed(session.handle(error)) }
        }
    }
}
