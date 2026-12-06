import MapKit
import SwiftUI

/// One city, the same from Discover and from My Places, and the app's way of exploring it: a full-screen map of the
/// city under a card that swipes up, like a place's page. Minimised, the card is a search bar in the tab bar's spot
/// ("Search Jardín", limited to the city and around it). Halfway or fully up it keeps the search at the top over the
/// city's photo, blurb, the spots you (or the friend whose passport you're in) have been to, and places we think you'd
/// enjoy; while you search, the results take their place. Fully up, the tab bar comes back.
struct CityPageView: View {
    let destination: Destination
    /// Whose spots to show; nil for your own.
    var ownerID: UUID?

    init(destination: Destination, ownerID: UUID? = nil) {
        self.destination = destination
        self.ownerID = ownerID
        // Opened from another map, the map starts on that same view and the card at that height, so nothing flashes.
        let kept = Self.handoffRegion[destination.id]
        _camera = State(initialValue: kept.map { .region($0) } ?? .automatic)
        _detent = State(initialValue: Self.handoffDetent[destination.id] ?? .half)
    }

    @Environment(AppServices.self) private var services
    @Environment(AppRouter.self) private var router
    @Environment(SessionStore.self) private var session
    @Environment(LibraryStore.self) private var library
    @Environment(ConnectionMonitor.self) private var connection
    @State private var model: ForYouModel?
    @State private var friendActivity: LoadPhase<[FriendAreaActivity]> = .idle
    @State private var placeSearch = PlaceSearch()
    @State private var query = ""
    @FocusState private var searching: Bool
    @Environment(\.openURL) private var openURL
    @State private var choosingMapsApp = false
    @State private var opening: String?
    @State private var openError: String?
    @State private var detent = GlobeSheetDetent.half
    @State private var spots: [ListEntry] = []
    @State private var mySpotCount = 0
    @State private var loadedSpots = false
    @State private var homes: [Destination] = []
    @State private var saved: [Destination] = []
    /// Marked as been without logging a place there.
    @State private var markedVisited = false
    /// Log tapped: Start → End shows under the buttons, and the visit is saved once both are picked.
    @State private var loggingDates = false
    @State private var logStart: Date?
    @State private var logEnd: Date?
    /// Set while filling the row with saved dates, so that isn't saved back.
    @State private var loadingDates = false
    @State private var loggingCity = false
    /// Somewhere you've been (not your home) always shows when you were there, picked or not.
    private var showsDates: Bool { isOwn && !isHome && (loggingDates || mySpotCount > 0 || markedVisited) }
    @State private var trips: [TripSummary] = []
    @State private var planningNewTrip = false
    @State private var selection: MapSelection<UUID>?
    @State private var camera: MapCameraPosition = .automatic
    /// The place open over this map, as in Apple Maps: one map, the card swaps.
    @State private var openPlace: UUID?
    /// What the city's map is showing now, for opening a place on the same view.
    @State private var cityViewRegion: MKCoordinateRegion?
    /// Places you've saved in this city (yours, or the friend's whose passport you're in).
    @State private var wishlist: [ListEntry] = []
    @State private var explainingSaved = false
    @State private var savedPlacesCache = Box<MyPlacesSnapshot?>(nil)

    /// The view and card height a city opened from another city's map keeps.
    @MainActor static var handoffRegion: [String: MKCoordinateRegion] = [:]
    @MainActor static var handoffDetent: [String: GlobeSheetDetent] = [:]

    private var isOwn: Bool { ownerID == nil || ownerID == session.userID }
    private var hasQuery: Bool { !query.trimmingCharacters(in: .whitespaces).isEmpty }
    /// Home cities can be stored under more than one region spelling, so they match by country and name.
    private var matchingHomes: [Destination] {
        homes.filter { $0.countryCode?.uppercased() == destination.countryCode?.uppercased() && GeographyKey.normalize($0.name) == GeographyKey.normalize(destination.name) }
    }
    private var isHome: Bool { !matchingHomes.isEmpty }
    private var matchingSaved: [Destination] {
        saved.filter { $0.countryCode?.uppercased() == destination.countryCode?.uppercased() && GeographyKey.normalize($0.name) == GeographyKey.normalize(destination.name) }
    }
    /// Places you've saved here and not been to: while there are any, the city is on your wishlist too.
    private var savedPlaceCount: Int { wishlist.filter { item in !spots.contains { $0.id == item.id } }.count }
    private var isSaved: Bool { !matchingSaved.isEmpty || (isOwn && savedPlaceCount > 0) }

    /// Roam's suggestions here, best first, leaving out anything already among your spots or saved.
    private var recommended: [DiscoverPlace] {
        let shown = Set(spots.map(\.id) + wishlist.map(\.id))
        return (model?.places ?? []).filter { !shown.contains($0.id) }
    }

    var body: some View {
        cityLayout
        // Fully up, the card makes room for the tab bar; lower down it has the bottom of the screen to itself.
        .roamTabBar(hidden: detent != .full)
        // The back button stays at every height, so a city opened from My Places goes back to where you were.
        .navigationTitle(destination.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.hidden, for: .navigationBar)
        .toolbar { if connection.isOnline { ToolbarItem(placement: .principal) { Color.clear.frame(width: 1, height: 1).accessibilityHidden(true) } } }
        // Searching wants room for the results.
        .onChange(of: searching) { _, focused in
            guard focused, detent != .full else { return }
            // The card glides up; it rebuilds the field, so the cursor goes back once it has settled.
            withAnimation(.smooth(duration: 0.35)) { detent = .full }
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(360))
                searching = true
            }
        }
        // Tapping a pin, or any place Apple shows on the map, opens that place's page.
        .onChange(of: selection) { _, picked in
            guard let picked else { return }
            selection = nil
            if let id = picked.value, let place = mapPins.map(\.place).first(where: { $0.id == id }) {
                fly(to: place, moveMap: false)
            } else if let feature = picked.feature {
                Task { await open(feature, moveMap: false) }
            }
        }
        .task(id: destination.id) {
            if Self.handoffRegion.removeValue(forKey: destination.id) == nil { camera = .region(cityRegion) }
            Self.handoffDetent.removeValue(forKey: destination.id)
            await reload()
        }
        // Saving or logging the open place recolours its pin.
        // Saving, logging or a home change refreshes your spots and home without reloading the suggestions.
        .onChange(of: library.revision) { _, _ in Task { await refreshMine() } }
        .task(id: query) {
            await placeSearch.run(query, services: services, scope: .city(destination))
        }
        .alert("You've saved \(savedPlaceCount) \(savedPlaceCount == 1 ? "place" : "places") here", isPresented: $explainingSaved) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("\(destination.name) stays on your wishlist while they're saved. Remove them from their pages to take it off.")
        }
        // Dates are optional: any change to them (picking, changing or removing one) is saved; the row stays showing them.
        .onChange(of: [logStart, logEnd]) { _, _ in
            if loadingDates { loadingDates = false; return }
            guard showsDates else { return }
            Task { await saveVisit() }
        }
        // Leaving with Log ticked records it, with whatever dates were picked (or none).
        .onDisappear {
            guard loggingDates, !markedVisited else { return }
            Task { await saveVisit() }
        }
        .sheet(isPresented: $loggingCity) {
            CityLogSheet(city: destination) {
                markedVisited = true
                library.noteChanged()
                Task { await reload() }
            }
        }
        .sheet(isPresented: $planningNewTrip) {
            TripEditorSheet(draft: TripDraft(), initialCities: [destination]) { trip in router.push(.trip(trip.id)) }
                .presentationBackground(Roam.paper)
        }
        .onChange(of: connection.isOnline, initial: true) { _, online in
            if !online { detent = .full }
        }
        .screenIdentifier("city-page")
    }

    private var cityLayout: some View {
        GlobeSheetLayout(detent: $detent, peekHeight: 72, bottomOverlap: detent == .full ? RoamTabBar.reservedHeight + 16 : 0,
                         headerLabel: destination.name, headerIdentifier: "city-sheet-header", onRefresh: { await reload() },
                         floatsWhenPeeking: true, floatingBottomMargin: RoamTabBar.margin, floatingSideMargin: RoamTabBar.sideMargin,
                         collapsesHeaderOnScroll: true, floatingHeight: RoamTabBar.height, headerTapToggles: detent != .peek,
                         locksFull: !connection.isOnline,
                         rowTitle: AnyView(VStack(alignment: .leading, spacing: 0) {
                             Text(destination.name).font(.roamDisplay(.title)).foregroundStyle(Roam.ink).lineLimit(1).minimumScaleFactor(0.6)
                                 .accessibilityAddTraits(.isHeader)
                             CityAreaLine(destination: destination)
                         }),
                         rowTrailing: isHome ? AnyView(cityHeader(showsPhoto: false, onlyHomeControls: true)) : nil) {
            cityMap
        } header: {
            // Minimised, the bubble is the search bar. Opened up, a see-through search bar sits over the city's name; scroll
            // and both give way to the city's name, small and white; scroll back up and they come back down.
            // Directions sit to the right of the search, as on a place's page.
            if detent == .peek {
                HStack(spacing: Theme.Spacing.s) {
                    searchField
                    // In the bubble's rounded end: the same gap on the right as above and below.
                    directionsButton.padding(.trailing, -(Theme.Spacing.l - Theme.Spacing.s))
                }
            } else {
                VStack(alignment: .leading, spacing: Theme.Spacing.m) {
                    // Search needs the connection, so offline the page starts at the city's name.
                    if connection.isOnline {
                        HStack(spacing: Theme.Spacing.s) {
                            searchField
                            directionsButton
                        }
                    }
                    cityHeader(showsPhoto: false)
                    if showsDates { logDates }
                }
            }
        } content: {
            if hasQuery {
                searchResults
            } else {
                cityInfo
            }
        }
    }

    // MARK: Map

    /// The city, with your spots in green and the places we'd suggest in red; tapping one opens it.
    /// The city in the middle of the map you can see above the card, not the middle of the screen.
    private var cityRegion: MKCoordinateRegion {
        ExperienceDetailView.visibleCentered(destination.coordinate, span: max(destination.radiusMeters * 2.2, 6_000))
    }

    /// Opens the place's page straight over this one, with no slide: its map starts on the view you were looking at
    /// (a pin tapped on the map is already on screen) or with the place in the middle of the visible map (from a card
    /// or search result), and its card is already halfway up.
    private func fly(to place: ExperienceSummary, moveMap: Bool = true) {
        searching = false
        ExperienceDetailView.handoff[place.id] = place.coordinate
        ExperienceDetailView.handoffRegion[place.id] = moveMap || cityViewRegion == nil
            ? ExperienceDetailView.visibleCentered(place.coordinate, span: ExperienceDetailView.placeSpan)
            : cityViewRegion
        var instant = Transaction()
        instant.disablesAnimations = true
        withTransaction(instant) { router.push(.experience(place.id)) }
    }

    /// Every pin on the city's map, each in its place's own colour: green where you've been, yellow if saved, red
    /// otherwise. Opening one keeps its colour.
    private var mapPins: [(place: ExperienceSummary, tint: Color, symbol: String)] {
        // Only your own places go on the map: where you've been, then what you've saved here. Suggestions stay in the list.
        // The place's own icon, green where you've been and yellow for what you've saved.
        spots.map { ($0.experience, PlaceState.visited.markerColor, "checkmark") }
            + wishlist.filter { item in !spots.contains { $0.id == item.id } }.map { ($0.experience, PlaceState.wishlist.markerColor, "bookmark.fill") }
    }

    private var cityMap: some View {
        Map(position: $camera, selection: $selection) {
            // With a place open, only it keeps the full pin; the rest shrink to dots so it stands out.
            ForEach(mapPins, id: \.place.id) { pin in
                if openPlace == nil || openPlace == pin.place.id {
                    Marker(pin.place.name, systemImage: pin.place.iconName, coordinate: pin.place.coordinate)
                        .tint(pin.tint)
                        .tag(MapSelection(pin.place.id))
                } else {
                    Annotation(pin.place.name, coordinate: pin.place.coordinate) {
                        Circle().fill(pin.tint).frame(width: 12, height: 12)
                            .overlay(Circle().stroke(.white, lineWidth: 2))
                            .shadow(color: .black.opacity(0.2), radius: 2, y: 1)
                    }
                    .annotationTitles(.hidden)
                    .tag(MapSelection(pin.place.id))
                }
            }
        }
        .mapStyle(.standard(elevation: .realistic, pointsOfInterest: .all))
        .mapFeatureSelectionDisabled { $0.kind != .pointOfInterest && $0.kind != .territory }
        .onMapCameraChange(frequency: .onEnd) { cityViewRegion = $0.region }
        .accessibilityLabel("Map of \(destination.name)")
        .accessibilityIdentifier("city-map")
    }

    // MARK: Search

    /// The blue directions circle a place's page has, here to the city, in Apple or Google Maps. A tap handler, like the
    /// place's: buttons in this card's header didn't get their taps.
    private var directionsButton: some View {
        Image(systemName: "arrow.triangle.turn.up.right.diamond.fill")
            .font(.headline)
            .foregroundStyle(.white)
            .frame(width: 38, height: 38)
            .background(Circle().fill(PlaceState.planned.markerColor))
            .contentShape(Circle().inset(by: -4))
            .onTapGesture { TapRecorder.named("citypageview.directionsbutton"); choosingMapsApp = true }
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { choosingMapsApp = true }
            .accessibilityLabel("Directions to \(destination.name)")
            .accessibilityIdentifier("city-directions")
            .confirmationDialog("Directions", isPresented: $choosingMapsApp, titleVisibility: .hidden) {
                Button("Apple Maps") { openInAppleMaps() }
                Button("Google Maps") { openInGoogleMaps() }
            }
    }

    private func openInAppleMaps() {
        let item = MKMapItem(placemark: MKPlacemark(coordinate: destination.coordinate))
        item.name = destination.name
        item.openInMaps(launchOptions: [MKLaunchOptionsDirectionsModeKey: MKLaunchOptionsDirectionsModeDefault])
    }

    private func openInGoogleMaps() {
        var parts = URLComponents(string: "https://www.google.com/maps/dir/")!
        parts.queryItems = [URLQueryItem(name: "api", value: "1"),
                            URLQueryItem(name: "destination", value: "\(destination.latitude),\(destination.longitude)")]
        if let url = parts.url { openURL(url) }
    }

    private var searchField: some View {
        // Minimised it sits in the bubble; opened up, it's the grey field, the same as My Places' search.
        RoamSearchField(prompt: "Search \(destination.name)", text: $query, focus: $searching,
                        style: detent == .peek ? .bare : .glass, identifier: "city-search")
    }

    /// Search 2: only cities near this one and places in or around it. A place opens on this map.
    @ViewBuilder private var searchResults: some View {
        if let openError { Text(openError).font(.footnote).foregroundStyle(Roam.signal) }
        PlaceSearchResults(query: query, placeSearch: placeSearch, kinds: [.places, .cities]) { pick in
            switch pick {
            case .experience(let place): fly(to: place)
            case .place(let hit): Task { await open(hit) }
            case .city(let city): router.push(.city(city))
            case .region, .country: break
            }
        }
    }

    private func open(_ feature: MapFeature, moveMap: Bool = true) async {
        // Another city on the map opens that city's page.
        if feature.kind == .territory {
            if let city = try? await services.places.destination(for: feature.coordinate),
               GeographyKey.normalize(city.name) != GeographyKey.normalize(destination.name) {
                // Like going place to place: the map stays put and the card keeps its height; only what's in it changes.
                Self.handoffRegion[city.id] = cityViewRegion
                Self.handoffDetent[city.id] = detent
                var instant = Transaction()
                instant.disablesAnimations = true
                withTransaction(instant) { router.push(.city(city)) }
            }
            return
        }
        guard let item = try? await MKMapItemRequest(feature: feature).mapItem,
              let candidate = MapKitPlaceSearchProvider.candidate(from: item),
              let place = try? await services.experiences.resolve(candidate) else { return }
        fly(to: place, moveMap: moveMap)
    }

    private func open(_ hit: SearchHit) async {
        opening = hit.id
        defer { opening = nil }
        do {
            let place = try await placeSearch.resolve(hit)
            openError = nil
            fly(to: place)
        } catch { openError = error.roamMessage }
    }

    // MARK: City

    private func placeRows(_ items: [PlaceMapItem]) -> some View {
        VStack(spacing: 0) {
            ForEach(items) { item in
                PlaceRow(item: item, showsDetail: false) { fly(to: item.experience) }
                if item.id != items.last?.id { RowSeparator() }
            }
        }
        .roamCard(padding: Theme.Spacing.m)
    }

    @ViewBuilder private var cityInfo: some View {
        CityPhoto(destination: destination)
        CityGuideCard(name: destination.name, region: destination.region, country: destination.countryName,
                      coordinate: destination.coordinate, showsPhoto: false)
        // One level down, as on a country's page: what you want to do here, then where you've been. No titles: the marks
        // on the rows say which is which.
        let saved = wishlist.filter { item in !spots.contains { $0.id == item.id } }
        if !saved.isEmpty { placeRows(saved.map { PlaceMapItem(experience: $0.experience, state: .wishlist) }) }
        if !spots.isEmpty { placeRows(spots.map { PlaceMapItem(experience: $0.experience, state: .visited) }) }
        // Friends' visits and suggestions load apart, but fail together when offline: one card, and Try again reloads both.
        let suggestionsFailed: Bool = { if case .failed = model?.phase ?? .loading { return true }; return false }()
        if let area = FriendVisitArea(city: destination), let rows = friendActivity.value, !rows.isEmpty {
            FriendAreaRows(area: area, activity: rows)
        } else if case .failed(let message) = friendActivity, !suggestionsFailed {
            InlineRetryView(message: message, hidesWhenOffline: true) { Task { await loadFriendActivity() } }
        }
        switch model?.phase ?? .loading {
        case .idle, .loading:
            SkeletonCards()
        case .failed(let message):
            InlineRetryView(message: message, hidesWhenOffline: true) {
                Task {
                    if case .failed = friendActivity { await loadFriendActivity() }
                    await model?.load(destination)
                }
            }
        case .loaded:
            if !recommended.isEmpty {
                // No heading: the suggestions just follow on. Lazy, so only the cards on screen build their maps.
                LazyVStack(spacing: Theme.Spacing.l) {
                    ForEach(recommended) { place in
                        DiscoverPlaceCard(experience: place.experience, path: place.coverPath, evidence: place.reason) {
                            fly(to: place.experience)
                        }
                        .notInterested { Task { await model?.hide(place) } }
                    }
                }
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("discover-places")
            }
        }
    }

    private func saveVisit() async {
        try? await services.plans.markCityVisited(destination, start: logStart.map { LocalDate(date: $0, timeZone: .current) },
                                                  end: logEnd.map { LocalDate(date: $0, timeZone: .current) })
        markedVisited = true
        library.noteChanged()
    }

    /// When you were there, right under the buttons.
    private var logDates: some View {
        // Green, as where you've been is.
        DateRangeRow(start: $logStart, end: $logEnd, tint: PlaceState.visited.markerColor)
            .transition(.opacity.combined(with: .move(edge: .top)))
    }

    private func cityHeader(showsPhoto: Bool, onlyHomeControls: Bool = false) -> some View {
        // Log ticks straight away; it's saved once both dates are picked or you leave the page.
        CityHeader(destination: destination, hasBeen: mySpotCount > 0 || markedVisited || loggingDates, spotCount: mySpotCount, isHome: isHome, showsPlanWithAI: loadedSpots && (mySpotCount == 0 || isHome),
                   // Your own buttons, even on a friend's view of the city (theirs is only the list of spots).
                   onToggleHome: loadedSpots ? { Task { await setHome(!isHome) } } : nil,
                   // No trips to your own home; Plan offers AI planning there instead.
                   trips: !isHome ? trips.filter { $0.phase(today: MyTimeline.today()) != .past } : nil,
                   onAddToTrip: { trip in Task { await add(to: trip) } },
                   onNewTrip: { planningNewTrip = true },
                   // Marking it been asks when you were there; unmarking just removes it.
                   onMarkVisited: { present in
                       // Logging a city is its own log: how it was, when, a note and the places you went.
                       if present { loggingCity = true }
                       else {
                           loggingDates = false; logStart = nil; logEnd = nil
                           Task {
                               // Places logged here are cleared too (the dialog said so), then the city itself.
                               try? await BeenClearing.clear(places: isOwn ? spots.map(\.id) : [], cities: [destination],
                                                             services: services, library: library)
                               markedVisited = false
                               await refreshMine()
                           }
                       }
                   },
                   isSaved: isSaved,
                   // Saved because of places saved here: it comes off with them, so tapping explains instead.
                   onToggleSaved: {
                       if isSaved && matchingSaved.isEmpty { explainingSaved = true } else { Task { await setSaved(!isSaved) } }
                   },
                   showsPhoto: showsPhoto, showsTitle: connection.isOnline, onlyHomeControls: onlyHomeControls)
    }

    /// A whole city on your wishlist; it shows on My Places' Saved tab.
    private func setSaved(_ present: Bool) async {
        if present {
            saved = (try? await services.plans.setCitySaved(destination, present: true)) ?? saved
        } else {
            for stored in matchingSaved { saved = (try? await services.plans.setCitySaved(stored, present: false)) ?? saved }
        }
        library.noteChanged()
    }

    private func refreshMine() async {
        let span = Log.span("load.city"); defer { span.end() }
        let own = await loadSpots(of: session.userID)
        mySpotCount = own.count
        if isOwn { spots = own }
        homes = (try? await services.plans.homeCities()) ?? homes
        // Saving or logging a place here updates its pin.
        if let me = session.userID, let saved = try? await services.lists.want(ownerID: me) {
            wishlist = saved.filter { CityMatch.same($0.experience, destination) }
        }
    }

    private func reload() async {
        async let friends: Void = loadFriendActivity()
        async let mine = loadSpots(of: session.userID)
        async let theirs = isOwn ? [] : loadSpots(of: ownerID)
        let own = await mine
        mySpotCount = own.count
        spots = isOwn ? own : await theirs
        loadedSpots = true
        // Your own state for the city's buttons (Log, Wishlist, Trip, Home), even on someone else's view of it, whose spots
        // fill the list.
        do {
            // Offline, each falls back to the copy saved with Profile, so the buttons still show what you've done here.
            homes = (try? await services.plans.homeCities()) ?? savedPlaces()?.homeCities ?? []
            trips = (try? await services.plans.myTrips()) ?? savedPlaces()?.trips ?? []
            saved = (try? await services.plans.savedCities()) ?? savedPlaces()?.savedCities ?? []
            if let me = session.userID, let passport = (try? await services.plans.passport(ownerID: me)) ?? savedPlaces()?.passport {
                let here = passport.flatMap(\.cities).filter { GeographyKey.normalize($0.city.name) == GeographyKey.normalize(destination.name)
                    && $0.city.countryCode?.uppercased() == destination.countryCode?.uppercased() }
                markedVisited = here.contains(where: \.isMarked)
                // When you were here, as saved, fills the Start → End row (loading them isn't a change to save).
                // The dates you gave it when logging it; failing those, the first and last of your visits to places there.
                let marked = here.first { $0.markedStart != nil || $0.markedEnd != nil }
                let first = marked?.markedStart ?? here.compactMap(\.firstVisit).min()
                let last = marked?.markedEnd ?? here.compactMap(\.lastVisit).max()
                if first != nil || last != nil {
                    let start = first?.date(), end = last?.date()
                    if start != logStart || end != logEnd {
                        loadingDates = true
                        logStart = start
                        logEnd = end
                    }
                }
            }
        }
        if let me = session.userID, let saved = (try? await services.lists.want(ownerID: me)) ?? savedPlaces()?.wishlist {
            wishlist = saved.filter { CityMatch.same($0.experience, destination) }
        }
        if model == nil { model = ForYouModel(plans: services.plans) }
        await model?.load(destination)
        await friends
        keepOrShowKept()
    }

    /// Online, keeps what loaded for next time; offline, shows what was kept in place of the failures.
    private func keepOrShowKept() {
        let key = destination.id, storage = services.storage, me = session.userID
        if let places = model?.phase.value, case .loaded = model?.phase {
            let friends = isOwn ? friendActivity.value : nil
            OfflineArea.keep(key, storage: storage, userID: me) { area in
                area.places = places
                if let friends { area.friends = friends }
            }
        } else if let kept = OfflineArea.read(key, storage: storage, userID: me) {
            model?.showKept(kept.places)
            if case .failed = friendActivity, let friends = kept.friends { friendActivity = .loaded(friends) }
            Log.action("city.opened_offline")
        }
    }

    /// The copy of your places saved with Profile, read once per page.
    private func savedPlaces() -> MyPlacesSnapshot? {
        if let cached = savedPlacesCache.value { return cached }
        guard let me = session.userID else { return nil }
        let read = services.storage.read(MyPlacesSnapshot.self, name: "my-places", userID: me)
        savedPlacesCache.value = read
        return read
    }

    private func loadFriendActivity() async {
        guard isOwn, let area = FriendVisitArea(city: destination) else { return }
        do { friendActivity = .loaded(try await services.plans.friendAreaActivity(in: area, friendID: nil)) }
        catch { if !Task.isCancelled { friendActivity = .failed(session.handle(error)) } }
    }

    /// Only cities are planned: the city joins the trip, and places you've saved here show up on it.
    private func add(to trip: TripSummary) async {
        try? await services.plans.setTripCity(tripID: trip.id, city: destination, present: true)
        library.noteChanged()
        router.push(.trip(trip.id))
    }

    private func setHome(_ present: Bool) async {
        if present {
            homes = (try? await services.plans.setHomeCity(destination, present: true)) ?? homes
            // A home counts as somewhere you've been (the server marks it too), so no visit dates are asked.
            markedVisited = true
            loggingDates = false; logStart = nil; logEnd = nil
        } else {
            for stored in matchingHomes { homes = (try? await services.plans.setHomeCity(stored, present: false)) ?? homes }
            // No longer home, it stays somewhere you've been; Start → End asks when you were there.
            markedVisited = true
            withAnimation(.snappy(duration: 0.25)) { loggingDates = true }
        }
        // My Places reloads its home cities.
        library.noteChanged()
    }

    private func loadSpots(of owner: UUID?) async -> [ListEntry] {
        guard let owner else { return [] }
        // Offline, your own places come from the copy saved with Profile.
        let loaded = try? await services.lists.been(ownerID: owner)
        guard let been = loaded ?? (owner == session.userID ? savedPlaces()?.been : nil) else { return [] }
        return been.filter { CityMatch.same($0.experience, destination) }
            .sorted { ($0.ownerScore?.tenths ?? -1) > ($1.ownerScore?.tenths ?? -1) }
    }

}

/// Finds the city at a point (or where you are) and shows its page; failing that, your home city or the last city you
/// looked at.
struct CityAtView: View {
    var coordinate: CLLocationCoordinate2D?

    @Environment(AppServices.self) private var services
    @Environment(DestinationStore.self) private var destinations
    @State private var city: Destination?
    @State private var lookedUp = false

    var body: some View {
        Group {
            if let city {
                CityPageView(destination: city)
            } else if lookedUp {
                EmptyStateView(systemImage: "map", title: "No city found", message: "Search for a city on Discover to explore it.")
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task {
            guard city == nil else { return }
            var point = coordinate
            if point == nil, case .located(let here, _) = await services.location.currentLocation(timeout: .seconds(5)) { point = here }
            if let point, let found = try? await services.places.destination(for: point) { city = found }
            if city == nil { city = (try? await services.plans.homeCities())?.first ?? destinations.lastSelected }
            lookedUp = true
        }
    }
}

/// A place's card: its photo, or a map of where it is when there's none, then who's been and the score.
struct DiscoverPlaceCard: View {
    let experience: ExperienceSummary
    var path: String?
    /// Why it's suggested ("Theo sent you this"); the category shows when there's no reason.
    var evidence: String?
    /// Smaller when it sits inside another card (a friend's log), so the corners stay concentric.
    var cornerRadius: CGFloat = Theme.cornerRadius
    /// Google's stars at the bottom right; off on a friend's log, which is about them, not the reviews.
    var showsRating = true
    let action: () -> Void

    /// The full-photo card: the name in white with why it's suggested under it, and just the stars at the bottom right;
    /// the rest (category, reviews) is on the place's page.
    var body: some View {
        Button(action: action) {
            HeroPhotoCard(path: path, url: experience.photoURL, title: experience.name,
                          subtitle: evidence ?? experience.category?.title ?? "", symbol: experience.iconName,
                          location: experience.coordinate, cornerRadius: cornerRadius)
                .overlay(alignment: .bottomTrailing) {
                    if showsRating, let rating = experience.googleRating {
                        Label(rating.formatted(.number.precision(.fractionLength(1))), systemImage: "star.fill")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white)
                            .padding(Theme.Spacing.l)
                            .accessibilityLabel("Rated \(rating.formatted(.number.precision(.fractionLength(1)))) stars")
                    }
                }
        }
        .buttonStyle(.plain)
        .tapID("foryou-place-\(experience.name)")
    }
}

/// A city's card for a list of cities: its photo (Google's, Wikipedia's when Google has none) with the name underneath.
struct CityPhotoCard: View {
    let destination: Destination
    var isHome = false

    @Environment(AppServices.self) private var services
    @State private var photo: AreaPhotos.Photo?

    var body: some View {
        PhotoCard(url: photo?.url, label: "Photo of \(destination.name)",
                  placeholderSymbol: "building.2", height: 160, location: destination.coordinate) {
            // The credit sits snug under the name.
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: Theme.Spacing.s) {
                    if isHome { Image(systemName: "house.fill").foregroundStyle(Roam.home).accessibilityLabel("Home") }
                    Text(destination.name).font(.roamTitle()).foregroundStyle(Roam.ink)
                    Spacer(minLength: 0)
                }
                if let credit = photo?.credit { Text("Photo: \(credit)").font(.caption2).foregroundStyle(Roam.inkMuted).lineLimit(1) }
            }
        }
        .task(id: destination.id) {
            photo = await AreaPhotos.city(services, name: destination.name, region: destination.region, country: destination.countryName,
                                          coordinate: destination.coordinate)
        }
    }
}

/// The city heads its page: name and where it is, Plan with AI when you haven't been, then its photo (Google's, Wikipedia's when Google has none).
struct CityHeader: View {
    let destination: Destination
    /// You've been: you have spots here (or just marked it).
    var hasBeen = false
    /// How many places you've logged here; while there are any, the city stays been.
    var spotCount = 0
    @State private var confirmingUnbeen = false
    @State private var markedNow = false
    private var beenHere: Bool { markedNow || hasBeen }
    var isHome = false
    var showsPlanWithAI = true
    /// Set (or unset) the city as home; nil when it isn't yours to change. Anywhere within 100 km of a home city counts
    /// as home and stays off your travel timeline.
    var onToggleHome: (() -> Void)?
    /// Your trips that haven't happened yet, to add this city to; nil when it isn't yours to plan.
    var trips: [TripSummary]?
    var onAddToTrip: (TripSummary) -> Void = { _ in }
    var onNewTrip: () -> Void = {}
    var onMarkVisited: (Bool) -> Void = { _ in }
    var isSaved = false
    var onToggleSaved: () -> Void = {}
    var showsPhoto = true
    /// Offline the name and country go up to the floating row (`CityAreaLine`), so the header starts at the actions.
    var showsTitle = true
    /// Just a home city's house and Plan, for the floating row offline (beside the name).
    var onlyHomeControls = false

    @Environment(AppRouter.self) private var router

    private var title: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: Theme.Spacing.s) {
                Text(destination.name).font(.roamDisplay(.title)).lineLimit(1).minimumScaleFactor(0.6).accessibilityAddTraits(.isHeader)
            }
            CityAreaLine(destination: destination)
        }
    }

    /// Round actions with a caption under each, laid out like a place's: been here (green), wishlist (yellow), add to a
    /// trip (blue), send (indigo), plan with AI (pink), then Home. A home city shows its house and Plan by the name instead.
    private var actionRow: some View {
        // Spread evenly across the card's width.
        HStack(spacing: 0) {
            if trips != nil {
                circle(beenHere ? "checkmark" : "plus", tint: PlaceState.visited.markerColor, filled: beenHere,
                       caption: beenHere ? "Been" : "Log", identifier: "city-log") {
                    // Tapping again asks before taking it back off where you've been.
                    if beenHere { confirmingUnbeen = true } else { onMarkVisited(true) }
                }
                // Taking it off asks first; with places logged here, it says they go too.
                .alert("Remove from places you've been?", isPresented: $confirmingUnbeen) {
                    Button("Remove", role: .destructive) { markedNow = false; onMarkVisited(false) }
                    Button("Cancel", role: .cancel) {}
                } message: {
                    if spotCount > 0 {
                        Text("This also clears the \(spotCount) \(spotCount == 1 ? "place" : "places") you've logged in \(destination.name).")
                    }
                }
                // Somewhere you've been isn't on your wishlist: once you've been, Wishlist greys out.
                // Once you've been (Log ticked), Wishlist is unticked and greyed out.
                circle(isSaved && !beenHere ? "bookmark.fill" : "bookmark", tint: beenHere ? Roam.inkFaint : PlaceState.wishlist.markerColor,
                       filled: isSaved && !beenHere, caption: isSaved && !beenHere ? "Saved" : "Wishlist", identifier: "city-wishlist") {
                    if !beenHere { onToggleSaved() }
                }
                Menu {
                    ForEach(trips ?? []) { trip in Button(trip.name) { onAddToTrip(trip) } }
                    Button("New trip", systemImage: "plus") { onNewTrip() }
                } label: {
                    circleLabel("airplane", tint: PlaceState.planned.markerColor, filled: false, caption: "Trip")
                }
                .accessibilityLabel("Add to a trip")
                .accessibilityIdentifier("city-trip")
            }
            // Send the city to friends, as on a place.
            circle("paperplane", tint: .indigo, filled: false, caption: "Send", identifier: "city-send") {
                router.sheet = .share(.city(destination), title: destination.name)
            }
            circle("sparkles", tint: .pink, filled: false, caption: "Plan", identifier: "foryou-research-open") {
                router.sheet = .researchBrief(destination)
            }
            // Home, last (a home city has its house up by the name instead).
            if let onToggleHome {
                circle("house", tint: Roam.home, filled: false, caption: "Home", identifier: "city-toggle-home", action: onToggleHome)
                    .accessibilityLabel("Set as home")
                    .accessibilityHint("Makes it a home city")
            }
        }
    }

    private func circle(_ symbol: String, tint: Color, filled: Bool, caption: String, identifier: String,
                        action: @escaping () -> Void) -> some View {
        Button(action: action) { circleLabel(symbol, tint: tint, filled: filled, caption: caption) }
            .buttonStyle(.plain)
            .accessibilityLabel(caption)
            .tapID(identifier)
    }

    private func circleLabel(_ symbol: String, tint: Color, filled: Bool, caption: String) -> some View {
        VStack(spacing: 6) {
            Image(systemName: symbol)
                .font(.headline)
                .foregroundStyle(filled ? .white : tint)
                .frame(width: 38, height: 38)
                .background(Circle().fill(filled ? tint : tint.opacity(0.15)))
            Text(caption).font(.caption2).foregroundStyle(Roam.ink).lineLimit(1).fixedSize()
        }
        .frame(maxWidth: .infinity)
        .contentShape(Rectangle())
    }

    var body: some View {
        if onlyHomeControls { homeControls } else { full }
    }

    /// A home city's solid house (tap to remove it as home), then Plan.
    @ViewBuilder private var homeControls: some View {
        HStack(spacing: Theme.Spacing.s) {
                    if let onToggleHome {
                        Button(action: onToggleHome) { Image(systemName: "house.fill") }
                            .buttonStyle(PillButtonStyle(isSelected: true))  // Ink with paper text (home is ink), so the house shows in dark mode too.
                            .accessibilityLabel("Home")
                            .accessibilityHint("Removes it as a home city")
                            .tapID("city-toggle-home")
                    }
                    Button { router.sheet = .researchBrief(destination) } label: { Label("Plan", systemImage: "sparkles") }
                        .buttonStyle(PillButtonStyle(tint: .pink))
                        .accessibilityLabel("Plan with AI")
                        .tapID("foryou-research-open")
        }
    }

    private var full: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.m) {
            if isHome {
                // A home city needs no row of actions: just its house and Plan, beside the name (offline they're up in the
                // floating row with it).
                if showsTitle {
                    HStack(alignment: .center, spacing: Theme.Spacing.s) {
                        title.layoutPriority(-1)
                        Spacer(minLength: Theme.Spacing.xs)
                        homeControls
                    }
                }
            } else {
                // The name, then the actions underneath, as on a place; Home is the last of them.
                if showsTitle { title }
                actionRow
            }
            // Credited once, under the blurb that follows.
            if showsPhoto { CityPhoto(destination: destination) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("discover-city-header")
    }
}

/// A city's photo: a carousel of your own when you have some there (from logging it and places in it), else its own
/// Google entry's (Wikipedia's when Google has none).
struct CityPhoto: View {
    let destination: Destination
    @Environment(AppServices.self) private var services
    @Environment(LibraryStore.self) private var library
    @State private var photo: AreaPhotos.Photo?
    @State private var mine: [String] = []

    var body: some View {
        // A ZStack always has a view to host `.task`; an empty Group would never run it.
        ZStack {
            if !mine.isEmpty {
                MyPhotoCarousel(paths: mine)
            } else if let photo {
                PlacePhotoView(url: photo.url, credit: photo.credit, label: "Photo of \(destination.name)", placeholderSymbol: "building.2",
                               height: 220, showsCredit: photo.credit != nil)
            }
        }
        .task(id: "\(destination.id)|\(library.revision)") {
            mine = await services.plans.myPhotos(experienceID: nil, country: destination.countryCode, region: nil, regionName: nil,
                                                 city: destination.name)
            if mine.isEmpty, photo == nil {
                photo = await AreaPhotos.city(services, name: destination.name, region: destination.region, country: destination.countryName,
                                              coordinate: destination.coordinate)
            }
        }
    }
}

/// When you were in a city you're marking as been: Start → End, both optional.
struct CityVisitDatesSheet: View {
    let city: Destination
    var onSaved: () -> Void

    @Environment(AppServices.self) private var services
    @Environment(\.dismiss) private var dismiss
    @State private var start: Date?
    @State private var end: Date?
    @State private var saving = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Form {
                Section { DateRangeRow(start: $start, end: $end) }
                    .floatingFormRow()
                if let error { Section { Text(error).foregroundStyle(Roam.signal) } }
            }
            .scrollContentBackground(.hidden)
            .background(Roam.paper)
            .navigationTitle(city.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button { dismiss() } label: { Image(systemName: "xmark") }.accessibilityLabel("Close")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { Task { await save() } }
                        .disabled(saving)
                        .tapID("city-dates-save")
                }
            }
        }
        .presentationDetents([.medium])
    }

    private func save() async {
        saving = true
        defer { saving = false }
        do {
            try await services.plans.markCityVisited(city, start: start.map { LocalDate(date: $0, timeZone: .current) },
                                                     end: end.map { LocalDate(date: $0, timeZone: .current) })
            onSaved()
            dismiss()
        } catch { self.error = error.roamMessage }
    }
}

/// A city's country as a slim grey chip that opens its page (as a place's city does), then its region.
struct CityAreaLine: View {
    let destination: Destination
    @Environment(AppRouter.self) private var router

    var body: some View {
        HStack(spacing: Theme.Spacing.s) {
            if let code = destination.countryCode?.uppercased(), code.count == 2 {
                Button { router.push(.country(code)) } label: {
                    HStack(spacing: 3) {
                        Text(CountryName.display(destination.countryName, code: code) ?? code).lineLimit(1)
                        Image(systemName: "chevron.right").font(.caption2.weight(.semibold))
                    }
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(Roam.ink)
                    .padding(.horizontal, 10)
                    .frame(height: 24)
                    .background(Capsule().fill(Roam.ink.opacity(0.08)))
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .tapID("city-open-country")
                // Its rounded end sits a touch left of the name so the two look lined up (optically, not by the pixel).
                .padding(.leading, -3)
                if let region = destination.region, !region.isEmpty, region != destination.name {
                    Text(region).font(.subheadline).foregroundStyle(Roam.inkMuted).lineLimit(1)
                }
            } else if !destination.subtitle.isEmpty {
                Text(destination.subtitle).font(.subheadline).foregroundStyle(Roam.inkMuted)
        }
        }
    }
}
