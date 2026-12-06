import MapKit
import SwiftUI

@MainActor
@Observable
final class ExperienceDetailModel {
    let experienceID: UUID
    private(set) var phase: LoadPhase<ExperienceDetail> = .idle
    private(set) var refreshError: String?
    private let services: AppServices
    private var generation = 0

    init(experienceID: UUID, services: AppServices) {
        self.experienceID = experienceID
        self.services = services
    }

    var detail: ExperienceDetail? { phase.value }

    /// Refresh keeps the current content on failure.
    func load() async {
        let span = Log.span("load.place"); defer { span.end() }
        generation += 1
        let token = generation
        // Opens straight away on the copy kept on the phone (offline pack, or the last time it was opened).
        if detail == nil, let saved = services.offline.detail(experienceID) { phase = .loaded(saved) }
        if detail == nil { phase = .loading }
        do {
            let detail = try await services.experiences.detail(experienceID: experienceID)
            try Task.checkCancellation()
            guard token == generation else { return }
            phase = .loaded(detail)
            refreshError = nil
            Task { await services.offline.keep([detail]) }
            // Google's photo and rating arrive in the background on the first visit, then the page refreshes once.
            if detail.summary.googleRating == nil || detail.summary.photoURL == nil,
               await services.plans.refreshGoogleDetails(experienceIDs: [experienceID]), token == generation,
               let refreshed = try? await services.experiences.detail(experienceID: experienceID), token == generation {
                phase = .loaded(refreshed)
            }
        } catch is CancellationError {
            guard token == generation else { return }
            if detail == nil { phase = .idle }
        } catch {
            guard token == generation else { return }
            if detail == nil { phase = .failed(error.roamMessage) }
            // Showing the kept copy with no connection: the offline circle already says so, and it reloads on reconnecting.
            else if !error.isConnectionProblem { refreshError = error.roamMessage }
        }
    }
}

/// S06 experience detail.
/// A place's page that can move to another place on the same map: tapping a nearby place swaps the card in place
/// rather than opening a new screen.
struct PlaceBrowserView: View {
    let startID: UUID

    @Environment(ConnectionMonitor.self) private var connection
    @Environment(AppServices.self) private var services
    @Environment(SessionStore.self) private var session
    @Environment(LibraryStore.self) private var library
    @State private var current: UUID?
    @State private var currentPlace: ExperienceSummary?
    @State private var camera: MapCameraPosition = .automatic
    @State private var placed = false
    @State private var selection: MapSelection<UUID>?
    @State private var mine: [(place: ExperienceSummary, tint: Color)] = []
    @State private var viewRegion: MKCoordinateRegion?
    @Environment(AppRouter.self) private var router

    var body: some View {
        let id = current ?? startID
        ZStack {
            // Offline there's no map: the page is the card, fully up, like a country's.
            if connection.isOnline { map } else { Theme.groupedCanvas.ignoresSafeArea() }
            // Only the card changes between places; the map underneath stays where it is.
            ExperienceDetailView(experienceID: id, overMap: true, startDetent: .half,
                                 onLoaded: { place in placeOnMap(place) },
                                 preview: currentPlace?.id == id ? currentPlace : mine.first { $0.place.id == id }?.place)
                .id(id)
        }
        .background((connection.isOnline ? Color.black : Theme.groupedCanvas).ignoresSafeArea())
        .navigationTitle(currentPlace?.name ?? "")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.hidden, for: .navigationBar)
        .toolbar { if connection.isOnline { ToolbarItem(placement: .principal) { Color.clear.frame(width: 1, height: 1).accessibilityHidden(true) } } }
        .task { await loadMine() }
        .onChange(of: library.revision) { _, _ in Task { await loadMine() } }
        .onChange(of: selection) { _, picked in
            guard let picked else { return }
            selection = nil
            if let id = picked.value, id != current ?? startID { show(id) }
            else if let feature = picked.feature { Task { await open(feature) } }
        }
    }

    /// Like pinned places in Apple Maps: your been (green) and saved (yellow) places are always dots on the map, and
    /// the place you're looking at is the one big pin.
    private var map: some View {
        let id = current ?? startID
        return Map(position: $camera, selection: $selection) {
            ForEach(mine.filter { $0.place.id != id }, id: \.place.id) { pin in
                Annotation(pin.place.name, coordinate: pin.place.coordinate) {
                    Circle().fill(pin.tint).frame(width: 12, height: 12)
                        .overlay(Circle().stroke(.white, lineWidth: 2))
                        .shadow(color: .black.opacity(0.2), radius: 2, y: 1)
                        // A finger-sized target around the small dot.
                        .frame(width: 36, height: 36)
                        .contentShape(Circle())
                        .onTapGesture { TapRecorder.named("experiencedetailview.map"); show(pin.place.id) }
                        .accessibilityAddTraits(.isButton)
                }
                .annotationTitles(.hidden)
            }
            if let place = currentPlace, place.id == id {
                Marker(place.name, systemImage: place.iconName, coordinate: place.coordinate)
                    .tint(mine.first { $0.place.id == id }?.tint ?? place.pinTint)
            }
        }
        .mapStyle(.standard(elevation: .realistic, pointsOfInterest: .all))
        .mapFeatureSelectionDisabled { $0.kind != .pointOfInterest && $0.kind != .territory }
        .onMapCameraChange(frequency: .onEnd) { viewRegion = $0.region }
        .ignoresSafeArea()
        .accessibilityLabel("Map")
        .accessibilityIdentifier("detail-map")
    }

    private func show(_ id: UUID) {
        if let known = mine.first(where: { $0.place.id == id })?.place { currentPlace = known }
        current = id
    }

    private func placeOnMap(_ place: ExperienceSummary) {
        currentPlace = place
        guard !placed else { return }
        placed = true
        // Opened from another map, it keeps that view; otherwise the place sits in the middle of the visible map.
        camera = .region(ExperienceDetailView.handoffRegion.removeValue(forKey: place.id)
                         ?? ExperienceDetailView.visibleCentered(place.coordinate, span: ExperienceDetailView.placeSpan))
    }

    private func open(_ feature: MapFeature) async {
        // A city on the map opens as a city, on the same view, without a slide.
        if feature.kind == .territory {
            guard let city = try? await services.places.destination(for: feature.coordinate) else { return }
            CityPageView.handoffRegion[city.id] = viewRegion
            CityPageView.handoffDetent[city.id] = .half
            var instant = Transaction()
            instant.disablesAnimations = true
            withTransaction(instant) { router.push(.city(city)) }
            return
        }
        guard let item = try? await MKMapItemRequest(feature: feature).mapItem,
              let candidate = MapKitPlaceSearchProvider.candidate(from: item),
              let place = try? await services.experiences.resolve(candidate) else { return }
        currentPlace = place
        current = place.id
    }

    private func loadMine() async {
        guard let me = session.userID else { return }
        async let been = services.lists.been(ownerID: me)
        async let saved = services.lists.want(ownerID: me)
        let beenList = (try? await been) ?? []
        let savedList = (try? await saved) ?? []
        let beenIDs = Set(beenList.map(\.id))
        mine = beenList.map { ($0.experience, PlaceState.visited.markerColor) }
            + savedList.filter { !beenIDs.contains($0.id) }.map { ($0.experience, PlaceState.wishlist.markerColor) }
    }
}

struct ExperienceDetailView: View {
    /// The name's size on the offline page; follows the text size setting.
    @ScaledMetric(relativeTo: .title) private var offlineTitleSize: CGFloat = 25
    @State private var plannedTrips: [String] = []
    @State private var choosingMapsApp = false
    @State private var sheetDetent = GlobeSheetDetent.half
    @State private var showsLookAround = false
    @State private var lookAround: MKLookAroundScene?
    let experienceID: UUID
    /// Opens another place on this same map; nil pushes it as its own page.
    var onOpenPlace: ((UUID) -> Void)? = nil
    /// Shown over another screen's map (a city's): only the card, the map behind it is that screen's.
    var overMap = false
    /// Over a city's map: the card's height to start at (the city card's), and a call once the place has loaded, so
    /// the city's card can hand over without a gap.
    var startDetent: GlobeSheetDetent? = nil
    var onLoaded: ((ExperienceSummary) -> Void)? = nil
    /// Over a city's map: what's known already, shown on the card at once while the rest loads.
    var preview: ExperienceSummary? = nil
    @State private var mapCamera: MapCameraPosition = .automatic
    @State private var cameraPlaced = false

    @Environment(AppServices.self) private var services
    @Environment(SessionStore.self) private var session
    @Environment(LibraryStore.self) private var library
    @Environment(AppRouter.self) private var router
    @Environment(\.openURL) private var openURL
    @Environment(ConnectionMonitor.self) private var connection
    @State private var friendMemories: [PublicMemory] = []
    @State private var recommendations: [DirectShare] = []
    /// Your own photos of this place (from your logs), shown ahead of Google's.
    @State private var myPhotos: [String] = []
    @State private var model: ExperienceDetailModel?
    @State private var memoriesModel: PublicMemoriesModel?
    @State private var reportTarget: ReportTarget?
    @State private var reportReason: ReportReason?
    @State private var pendingDeletion: DetailDeletion?
    @State private var failedDeletion: DetailDeletion?
    @State private var actionError: String?
    @State private var deleting = false
    @State private var nearbyFeature: MapFeature?
    @State private var choosingBeen = false
    /// The card rises from the bottom once the page is up, as in Apple Maps.
    @State private var cardRisen = false

    /// How much of the map a place shows; a city page flies to this before opening one, so the maps line up.
    static let placeSpan: CLLocationDistance = 1_500
    /// Where a city's map left off for a place it's opening.
    @MainActor static var handoff: [UUID: CLLocationCoordinate2D] = [:]
    /// The exact view a place should open on (the map you were just looking at), so nothing moves.
    @MainActor static var handoffRegion: [UUID: MKCoordinateRegion] = [:]
    @State private var mapRegion: MKCoordinateRegion?

    /// A region with the point in the middle of the map you can see above the card at half height (not the middle of
    /// the screen).
    static func visibleCentered(_ point: CLLocationCoordinate2D, span: CLLocationDistance) -> MKCoordinateRegion {
        let latitudeDelta = span / 111_000
        // The card covers roughly the lower 45%; the visible map's middle sits about 22% of a screen above centre.
        let center = CLLocationCoordinate2D(latitude: point.latitude - latitudeDelta * 0.22, longitude: point.longitude)
        return MKCoordinateRegion(center: center, latitudinalMeters: span, longitudinalMeters: span)
    }
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        Group {
            switch model?.phase ?? .idle {
            case .idle, .loading:
                if overMap {
                    // The card is there at once with the name and area; the rest fills in when it loads.
                    GlobeSheetLayout(detent: $sheetDetent, peekHeight: 150, bottomOverlap: sheetDetent == .full ? RoamTabBar.reservedHeight + 16 : 0, headerLabel: preview?.name ?? "",
                                     headerIdentifier: "detail-sheet-header", floatsWhenPeeking: true, collapsesHeaderOnScroll: true,
                                     seeThrough: true, locksFull: !connection.isOnline) {
                        Color.clear.allowsHitTesting(false)
                    } header: {
                        VStack(alignment: .leading, spacing: 0) {
                            Text(preview?.name ?? "").font(.roamTitle()).foregroundStyle(Roam.ink).lineLimit(1)
                            if sheetDetent != .peek, let preview {
                                Text([preview.category?.title, preview.areaLine.isEmpty ? nil : preview.areaLine].compactMap { $0 }.joined(separator: " · "))
                                    .font(.subheadline).foregroundStyle(Theme.secondaryText).lineLimit(1).padding(.top, -4)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    } content: {
                        SkeletonList(rows: 4)
                    }
                    .onAppear {
                        if let startDetent { sheetDetent = connection.isOnline ? startDetent : .full }
                    }
                } else if let center = Self.handoff[experienceID] {
                    // Arriving from a city's map: show the same map while the place loads, so nothing jumps.
                    Map(initialPosition: .region(Self.handoffRegion[experienceID] ?? Self.visibleCentered(center, span: Self.placeSpan)))
                        .mapStyle(.standard(elevation: .realistic, pointsOfInterest: .all))
                        .ignoresSafeArea()
                        .accessibilityIdentifier("experience-loading")
                } else {
                    ScrollView { SkeletonList(rows: 6).padding() }
                        .accessibilityIdentifier("experience-loading")
                }
            case .failed(let message):
                ScrollView {
                    EmptyStateView(systemImage: "exclamationmark.triangle", title: "Couldn't load this place", message: message,
                                   primaryTitle: "Try again", primaryAction: { Task { await model?.load() } })
                }
            case .loaded(let detail):
                content(detail)
                    .onAppear {
                        guard !cardRisen else { return }
                        if overMap {
                            // Over a city's map the card is already there: only what's in it changes.
                            if preview == nil, let startDetent { sheetDetent = connection.isOnline ? startDetent : .full }
                            cardRisen = true
                            onLoaded?(detail.summary)
                        } else {
                            Self.handoff.removeValue(forKey: experienceID)
                            withAnimation(.snappy(duration: 0.32)) { cardRisen = true }
                        }
                    }
            }
        }
        .background(overMap ? Color.clear : Theme.groupedCanvas)
        // The place's card takes the tab bar's spot and runs to the bottom of the screen.
        .modifier(PlacePageChrome(enabled: !overMap, title: model?.detail?.summary.name ?? ""))
        // Over the map, as on a city: fully up, Discover / Friends / My Places are at the bottom; lower down the card has it.
        .roamTabBar(hidden: overMap && sheetDetent != .full)
        .sheet(item: $reportTarget) { target in
            ReportSheet(target: target, title: reportTitle(target), suggestedReason: reportReason)
        }
        .alert(pendingDeletion?.title ?? "Confirm removal", isPresented: Binding(
            get: { pendingDeletion != nil }, set: { if !$0 { pendingDeletion = nil } }), presenting: pendingDeletion) { action in
                Button(action.buttonTitle, role: .destructive) { Task { await confirmDeletion(action) } }
                    .tapID(action.confirmID)
                Button("Cancel", role: .cancel) {}
            } message: { action in Text(action.message) }
        .safeAreaInset(edge: .bottom) {
            if let actionError {
                InlineRetryView(message: actionError, retryTitle: failedDeletion == nil ? "Dismiss" : "Try again", retriesOnReconnect: false) {
                    if let failedDeletion { Task { await confirmDeletion(failedDeletion) } } else { self.actionError = nil }
                }.padding().background(.bar).accessibilityIdentifier("detail-action-error")
            }
        }
        .task {
            if let owner = session.userID {
                let name = "detail-pending-delete-\(experienceID.uuidString)"
                if let retained = services.storage.read(DetailDeletion.self, name: name, userID: owner) {
                    failedDeletion = retained
                    actionError = "A removal response was interrupted. Retry the same request to confirm its result."
                }
            }
            if model == nil { model = ExperienceDetailModel(experienceID: experienceID, services: services) }
            if memoriesModel == nil { memoriesModel = PublicMemoriesModel(experienceID: experienceID, service: services.memories) }
            await reload()
        }
        .onChange(of: library.revision) { _, _ in Task { await reload() } }
        // Opened offline from the kept copy: fresh once the connection is back.
        .onChange(of: connection.reconnects) { _, _ in Task { await reload() } }
        // Offline there's no map to show, so the card is fully up (and stays up), like a country's page.
        .onChange(of: connection.isOnline, initial: true) { _, online in
            if !online { sheetDetent = .full }
        }
        .onChange(of: memoriesModel?.authError) { _, error in if let error { _ = session.handle(error) } }
        .screenIdentifier("experience-detail")
        // Look Around beside back, while the map shows (not with the card fully up).
        .toolbar {
            if let lookAround, sheetDetent != .full {
                ToolbarItem(placement: .topBarLeading) { lookAroundButton(lookAround) }
            }
        }
    }

    /// The place on a full-screen map you can move around, with everything about it on a card that swipes up over it.
    private func content(_ detail: ExperienceDetail) -> some View {
        let summary = detail.summary
        return GlobeSheetLayout(detent: $sheetDetent, peekHeight: 150, bottomOverlap: sheetDetent == .full ? RoamTabBar.reservedHeight + 16 : 0, headerLabel: summary.name,
                                headerIdentifier: "detail-sheet-header", onRefresh: { await reload() }, floatsWhenPeeking: true,
                                collapsesHeaderOnScroll: true,
                                cardHidden: !cardRisen, seeThrough: overMap, locksFull: !connection.isOnline,
                                rowTitle: AnyView(VStack(alignment: .leading, spacing: 2) {
                                    // Between the card's title and a city page's: the card's looked small on a full page, a city's too big.
                                    Text(summary.name).font(.system(size: offlineTitleSize, weight: .bold, design: .rounded))
                                        .foregroundStyle(Roam.ink).lineLimit(2).minimumScaleFactor(0.7)
                                        .accessibilityAddTraits(.isHeader)
                                    areaLine(summary)
                                })) {
            if overMap { Color.clear.allowsHitTesting(false) } else { placeMap(detail) }
        } header: {
            // Just the name and directions, so the bubble over the map stays short.
            HStack(alignment: .center, spacing: Theme.Spacing.s) {
                // Opened up, the city sits right under the name.
                VStack(alignment: .leading, spacing: 0) {
                    // Offline the name is in the floating row at the top instead.
                    if connection.isOnline {
                        Text(summary.name)
                            .font(.roamTitle())
                            .foregroundStyle(Roam.ink)
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                            .accessibilityAddTraits(.isHeader)
                    }
                    // Offline the city and rating go up to the floating row with the name.
                    if sheetDetent != .peek, connection.isOnline {
                        areaLine(summary).padding(.top, 2)
                    }
                }
                Spacer(minLength: 0)
                // Offline, directions sit with Log, Save and Send instead.
                if connection.isOnline {
                Image(systemName: "arrow.triangle.turn.up.right.diamond.fill")
                    .font(.headline)
                    .foregroundStyle(.white)
                    .frame(width: 38, height: 38)
                    .background(Circle().fill(PlaceState.planned.markerColor))
                    .contentShape(Circle().inset(by: -4))
                    .onTapGesture { TapRecorder.named("experiencedetailview.content-2"); choosingMapsApp = true }
                // Sit in the bubble's rounded end: the same gap on the right as above and below.
                .padding(.trailing, sheetDetent == .peek ? -(Theme.Spacing.l - Theme.Spacing.s) : 0)
                .accessibilityAddTraits(.isButton)
                .accessibilityAction { choosingMapsApp = true }
                .accessibilityLabel("Directions to \(summary.name)")
                .accessibilityIdentifier("detail-directions")
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .confirmationDialog("Directions", isPresented: $choosingMapsApp, titleVisibility: .hidden) {
                Button("Apple Maps") { openInMaps(detail) }
                Button("Google Maps") { openInGoogleMaps(detail) }
            }
            // Log, Save and Send sit in the card's fixed header, under the name, as in Apple Maps (buttons in the
            // scrolling part weren't reliably receiving taps).
            if sheetDetent != .peek {
                actionRow(detail).padding(.top, Theme.Spacing.m + 2)
            }
        } content: {
                if !galleryItems(summary).isEmpty {
                    PlaceGallery(items: galleryItems(summary), placeName: summary.name)
                }
                // The place's Wikipedia blurb when it has an article pinned close by (Besseggen, Stanley Park); a big
                // outdoor place's pin can sit kilometres from ours, so it may be further off.
                if !detail.isLocality {
                    CityGuideCard(name: summary.name, region: summary.region, country: summary.countryName, coordinate: summary.coordinate,
                                  showsPhoto: false, within: summary.category == .outdoors ? 30_000 : 3_000, emptySpacing: Theme.Spacing.xl)
                }
                if !recommendations.isEmpty {
                    VStack(alignment: .leading, spacing: Theme.Spacing.m) {
                        ForEach(recommendations) { share in
                            VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
                                Button { router.push(.member(share.sender.id)) } label: {
                                    Label("\(share.sender.displayName) sent you this", systemImage: "paperplane")
                                        .font(.subheadline.weight(.semibold))
                                }.tapID("experiencedetailview.paperplane")
                                .buttonStyle(.plain)
                                if !share.message.isEmpty { Text(share.message).font(.subheadline) }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    .roamCard()
                    .accessibilityIdentifier("place-recommendations")
                }
                SocialNavigationRow(title: "Add to list", symbol: "list.bullet") {
                    router.sheet = .addToList(experienceID: summary.id, name: summary.name)
                }
                .roamCard(padding: Theme.Spacing.m)
                // What you logged here comes first, right under the photos and blurb.
                memories(detail)
                if let refreshError = model?.refreshError {
                    InlineRetryView(message: refreshError, hidesWhenOffline: true) { Task { await model?.load() } }
                }
                if detail.isLocality {
                    Label("Town or city — logged as a Day Trip destination", systemImage: "signpost.right").font(.footnote).foregroundStyle(Theme.secondaryText)
                }
                // Your own stars from your ranking come first, then friends' visits at this place.
                FriendMemoriesSection(memories: friendMemories, yours: yours(detail), onOpenVisits: { friend in
                    // A friend who's been opens their profile.
                    router.push(.member(friend.id))
                },
                                      onReport: { target in reportReason = nil; reportTarget = target })
                if detail.isLocality {
                    CityGuideCard(name: summary.locality ?? summary.name, region: summary.region, country: summary.countryName, coordinate: summary.coordinate)
                }
                if detail.providerStatus == .unavailable {
                    Label("This listing is no longer available in Apple Maps. Your memories stay here.", systemImage: "exclamationmark.triangle")
                        .font(.footnote).foregroundStyle(Theme.fine)
                }
                // Left out while offline with nothing loaded (it reloads when the connection is back).
                if let memoriesModel, !memoriesModel.unreachable, !memoriesModel.hasLoaded || memoriesModel.memories.contains(where: { !$0.isOwn && !friendMemories.map(\.id).contains($0.id) }) {
                    PublicMemoriesSection(model: memoriesModel, onOpenAuthor: { router.push(.member($0)) },
                                          onOpenPhotos: { router.push(.gallery(experienceID: experienceID, visitID: $0)) },
                                          onReport: { target in reportReason = nil; reportTarget = target },
                                          excludedIDs: Set(friendMemories.map(\.id)))
                }
        }
        .toolbarBackground(.hidden, for: .navigationBar)
        .task(id: summary.id) {
            let appleItem = await AppleMapsLookup.mapItem(for: summary)
            lookAround = await AppleMapsLookup.lookAroundScene(item: appleItem, coordinate: summary.coordinate)
        }
    }

    /// The place's photo first, then photos from friends' visits. Look Around is a button on the map.
    private func galleryItems(_ summary: ExperienceSummary) -> [PlaceGalleryItem] {
        var items: [PlaceGalleryItem] = []
        // Your own photos of it take Google's place (for you); friends' visit photos follow either way.
        if !myPhotos.isEmpty { items += myPhotos.map { .visitPhoto(path: $0, credit: "You") } }
        else if let url = summary.photoURL { items.append(.photo(url, credit: summary.photoCredit)) }
        // Friends' visit photos, each credited to whoever took it.
        let visitPhotos = friendMemories.flatMap { memory in
            memory.media.sorted { $0.position < $1.position }.map { (path: $0.path, credit: memory.author.displayName) }
        }.prefix(8)
        items += visitPhotos.map { .visitPhoto(path: $0.path, credit: $0.credit) }
        return items
    }

    private func reload() async {
        async let detail: Void = model?.load() ?? ()
        async let memories: Void = memoriesModel?.load() ?? ()
        async let friends = try? services.plans.friendMemories(experienceID: experienceID)
        async let mine = services.plans.myPhotos(experienceID: experienceID, country: nil, region: nil, regionName: nil, city: nil)
        async let shares = try? services.plans.sharedWithMe()
        let loadedFriends = await friends
        recommendations = (await shares ?? []).filter { $0.experience?.id == experienceID }
        _ = await (detail, memories)
        if let loadedFriends { friendMemories = loadedFriends }
        myPhotos = await mine
    }

    private func reportTitle(_ target: ReportTarget) -> String {
        if reportReason == .incorrectPlaceOrCategory { return "Report category issue" }
        if case .visit = target { return "Report memory" }
        return "Report a problem"
    }

    /// Apple's street-level view of the spot, from a binoculars button in the top bar beside back.
    private func lookAroundButton(_ scene: MKLookAroundScene) -> some View {
        Button { showsLookAround = true } label: { Image(systemName: "binoculars.fill") }
        .lookAroundViewer(isPresented: $showsLookAround, initialScene: scene)
        .accessibilityLabel("Look Around")
        .tapID("detail-look-around")
    }

    /// The place on a map that fills the screen behind the card; pan and zoom freely.
    private func placeMap(_ detail: ExperienceDetail) -> some View {
        let coordinate = detail.summary.coordinate
        let span: CLLocationDistance = detail.isLocality ? 20_000 : Self.placeSpan
        return Map(position: $mapCamera, selection: $nearbyFeature) {
            Marker(detail.summary.name, systemImage: PlaceIcon.symbol(appleType: detail.summary.providerCategory, category: detail.myRating?.category ?? detail.summary.category),
                   coordinate: coordinate)
                .tint(detail.myRating != nil ? PlaceState.visited.markerColor : detail.summary.pinTint)
        }
        .mapStyle(.standard(elevation: .realistic, pointsOfInterest: .all))
        // Tapping a nearby place Apple shows on the map opens that place's page.
        .mapFeatureSelectionDisabled { $0.kind != .pointOfInterest }
        .onChange(of: nearbyFeature) { _, feature in
            guard let feature else { return }
            nearbyFeature = nil
            Task {
                guard let item = try? await MKMapItemRequest(feature: feature).mapItem,
                      let candidate = MapKitPlaceSearchProvider.candidate(from: item),
                      let place = try? await services.experiences.resolve(candidate), place.id != experienceID else { return }
                // The tapped place is already on screen, so the map stays exactly where it is; only the card changes.
                Self.handoff[place.id] = place.coordinate
                if let mapRegion { Self.handoffRegion[place.id] = mapRegion }
                if let onOpenPlace { onOpenPlace(place.id) } else { router.push(.experience(place.id)) }
            }
        }
        .onMapCameraChange(frequency: .onEnd) { mapRegion = $0.region }
        .onAppear {
            guard !cameraPlaced else { return }
            cameraPlaced = true
            // Opened from another map, it keeps that view; otherwise the place sits in the middle of the visible map.
            mapCamera = .region(Self.handoffRegion.removeValue(forKey: experienceID) ?? Self.visibleCentered(coordinate, span: span))
        }
        .accessibilityLabel("Map showing \(detail.summary.name)")
        .accessibilityIdentifier("detail-map")
    }

    /// The place's state is shown by its button alone: once you've been, planned or saved it, that button fills in
    /// and the other two step aside. Send is always there.
    /// The city, as a slim grey chip that opens its page, and the Google rating.
    private func areaLine(_ summary: ExperienceSummary) -> some View {
        HStack(spacing: Theme.Spacing.s) {
            if let city = summary.locality, !city.isEmpty {
                // A tap handler, like Log and Save: Buttons in this card didn't get their taps.
                HStack(spacing: 3) {
                    Text(city).lineLimit(1)
                    Image(systemName: "chevron.right").font(.caption2.weight(.semibold))
                }
                .font(.subheadline.weight(.medium))
                .foregroundStyle(Roam.ink)
                .padding(.horizontal, 10)
                .frame(height: 24)
                .background(Capsule().fill(Roam.ink.opacity(0.08)))
                .contentShape(Capsule())
                .onTapGesture { TapRecorder.named("experiencedetailview.content"); Task { await openCity(summary) } }
                .accessibilityAddTraits(.isButton)
                .accessibilityAction { Task { await openCity(summary) } }
                .accessibilityLabel("Open \(city)")
                .accessibilityIdentifier("detail-open-city")
                // Its rounded end sits a touch left of the name so the two look lined up (optically, not by the pixel).
                .padding(.leading, -3)
            }
            googleRating(summary)
        }
    }

    private func actionRow(_ detail: ExperienceDetail) -> some View {
        let id = detail.summary.id
        let rated = detail.myRating != nil
        let visited = rated || detail.summary.viewer.hasVisits
        let planned = !visited && !plannedTrips.isEmpty
        let saved = !visited && !planned && library.isBookmarked(id)
        // Only cities are planned; a place is saved, then shows up on any trip to its city.
        let anyState = visited || saved
        // A place is either somewhere you've been or somewhere you want to go: once you've been, Save greys out.
        // A saved place can still be logged, which moves it to been.
        return VStack(alignment: .leading, spacing: Theme.Spacing.s) {
            HStack(spacing: Theme.Spacing.m) {
                do {
                    circleAction(visited ? "checkmark" : "plus", tint: PlaceState.visited.markerColor, filled: visited, caption: visited ? "Been" : "Log",
                                 label: visited ? "Been here" : "Log a visit", identifier: rated ? "detail-add-visit" : "detail-log") {
                        // Been here offers only taking the place off where you've been; + Add visit is on your visits card.
                        if visited { choosingBeen = true } else { Task { await openLog(.firstLog) } }
                    }
                    .confirmationDialog("Been here", isPresented: $choosingBeen, titleVisibility: .hidden) {
                        // The one confirmation: picking it here removes it.
                        Button("Delete", role: .destructive) { Task { await removeBeen(detail) } }
                    } message: {
                        Text("Removing deletes your visits here, with their notes and photos, and your ranking.")
                    }
                    .disabled(deleting || failedDeletion != nil)
                }
                circleAction(saved ? "bookmark.fill" : "bookmark", tint: PlaceState.wishlist.markerColor, filled: saved,
                             caption: saved ? "Saved" : "Save", label: saved ? "Saved. Tap to remove" : "Save", identifier: "detail-save",
                             inactive: visited) {
                    Task { await library.setBookmark(id, saved: !library.isBookmarked(id)) }
                }
                circleAction("paperplane", tint: .indigo, filled: false, caption: "Send", label: "Send", identifier: "detail-recommend") {
                    router.sheet = .share(.place(id), title: detail.summary.name)
                }
                // Offline the name takes the top row, so directions join this row.
                if !connection.isOnline {
                    circleAction("arrow.triangle.turn.up.right.diamond.fill", tint: PlaceState.planned.markerColor, filled: true,
                                 caption: "Directions", label: "Directions to \(detail.summary.name)", identifier: "detail-directions-offline") {
                        choosingMapsApp = true
                    }
                }
                Spacer(minLength: 0)
            }
            .animation(.spring(duration: 0.3), value: anyState)
            .task(id: "\(id)-\(library.revision)") { plannedTrips = await PlannedPlaces.trips(holding: id, services: services) }
            if let error = library.lastError {
                InlineRetryView(message: error, retryTitle: "Dismiss") { library.clearError() }
            }
        }
    }

    /// A round icon button: filled in its colour when on (or always, for the main action), tinted outline otherwise.
    /// `inactive` greys the button out and ignores taps.
    private func circleAction(_ symbol: String, tint: Color, filled: Bool, caption: String, label: String, identifier: String,
                              inactive: Bool = false, action: @escaping () -> Void) -> some View {
        let color = inactive ? Roam.inkFaint : tint
        // A tap handler rather than a Button: on a place's card over a city's map, Buttons never received their taps.
        return VStack(spacing: 6) {
            Image(systemName: symbol)
                .font(.headline)
                .foregroundStyle(filled && !inactive ? .white : color)
                // The same size as the directions button.
                .frame(width: 38, height: 38)
                .background(Circle().fill(filled && !inactive ? color : color.opacity(0.15)))
            Text(caption).font(.caption2).foregroundStyle(inactive ? Roam.inkFaint : Roam.ink).lineLimit(1).fixedSize()
        }
        .frame(minWidth: 52)
        .contentShape(Rectangle())
        .onTapGesture { TapRecorder.named("experiencedetailview.circleaction"); if !inactive { action() } }
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { action() }
        .accessibilityLabel(label)
        .accessibilityIdentifier(identifier)
    }


    /// Your logs of it, as rows like My Places' trips; swiping one away deletes it straight away.
    @ViewBuilder private func memories(_ detail: ExperienceDetail) -> some View {
        if !detail.myVisits.isEmpty {
            let summary = detail.summary
            MyVisitsCard(visits: detail.myVisits, placePhotoURL: summary.photoURL,
                         coordinate: summary.coordinate, symbol: summary.iconName, disabled: deleting || failedDeletion != nil,
                         onAdd: { Task { await openLog(detail.myRating != nil ? .addVisit : .firstLog) } },
                         // Editing is the log screen again, filled in with the visit.
                         onEdit: { visit in
                             router.sheet = .log(LogRequest(experience: summary, mode: .editVisit,
                                                            suggestedCategory: detail.myRating?.category ?? summary.category,
                                                            destinationTimeZone: detail.timeZoneIdentifier, categoryLocked: true,
                                                            existingVisit: visit))
                         },
                         onDelete: { visit in
                             Task { await confirmDeletion(DetailDeletion(experienceID: experienceID, visitID: visit.id,
                                                                         lastVisit: detail.myVisits.count == 1 && detail.myRating != nil)) }
                         })
        }
    }

    private func yours(_ detail: ExperienceDetail) -> FriendMemoriesSection.Yours? {
        guard let rating = detail.myRating, let me = session.profile?.summary else { return nil }
        let latest = detail.myVisits.compactMap(\.visitDate.date).max()
        return .init(member: me, score: rating.score,
                     lastVisit: detail.myVisits.first { $0.visitDate.date == latest }?.visitDate)
    }

    /// Google's stars on one line beside the city, with how many reviews they're from.
    @ViewBuilder private func googleRating(_ summary: ExperienceSummary) -> some View {
        if let rating = summary.googleRating {
            let value = String(format: "%.1f", rating)
            HStack(spacing: 3) {
                Image(systemName: "star.fill").font(.caption)
                Text(value).fontWeight(.semibold)
                if let count = summary.googleRatingCount {
                    Text("(\(count.formatted(.number.notation(.compactName))))").foregroundStyle(Roam.inkMuted)
                }
            }
            .font(.subheadline)
            .foregroundStyle(Roam.ink)
            .monospacedDigit()
            .lineLimit(1)
            .fixedSize()
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Google rating \(value) out of 5\(summary.googleRatingCount.map { " from \($0) reviews" } ?? "")")
            .accessibilityIdentifier("detail-google-rating")
        }
    }

    private func overflowMenu(_ detail: ExperienceDetail) -> some View {
        Menu {
            if let website = detail.website {
                Button { openURL(website) } label: { Label("Website", systemImage: "safari") }
                    .tapID("detail-website")
            }
            if let phone = detail.phone, let url = URL(string: "tel:\(phone.filter { $0.isNumber || $0 == "+" })") {
                Button { openURL(url) } label: { Label("Call", systemImage: "phone") }
                    .tapID("detail-call")
            }
            if detail.myRating != nil {
                Button { Task { await openLog(.rerank) } } label: { Label("Rank again", systemImage: "arrow.triangle.2.circlepath") }
                    .disabled(deleting || failedDeletion != nil)
                    .tapID("detail-rerank")
                Button(role: .destructive) {
                    pendingDeletion = DetailDeletion(experienceID: experienceID, visitID: nil, lastVisit: false)
                } label: { Label("Remove ranking", systemImage: "minus.circle") }
                .disabled(deleting || failedDeletion != nil)
                .tapID("detail-remove-ranking")
            }
            Button { openInMaps(detail) } label: { Label("Open in Maps", systemImage: "map") }
            if detail.categoryLocked {
                Button {
                    reportReason = .incorrectPlaceOrCategory
                    reportTarget = .experience(detail.summary.id)
                } label: { Label("Report category issue", systemImage: "tag.slash") }
            }
            Button {
                reportReason = nil
                reportTarget = .experience(detail.summary.id)
            } label: { Label("Report a problem", systemImage: "flag") }
        } label: {
            Image(systemName: "ellipsis.circle").accessibilityLabel("More")
        }
        .accessibilityIdentifier("detail-overflow")
    }

    private func openLog(_ mode: LogRequest.Mode) async {
        do { router.sheet = .log(try await services.makeLogRequest(experienceID: experienceID, mode: mode)) }
        catch { actionError = session.handle(error) }
    }

    /// The place's city page, found from where the place is.
    /// Opens the town the chip names, not just whatever town is closest (Besseggen's chip says Vågå, but Tessand is nearer).
    private func openCity(_ place: ExperienceSummary) async {
        if let town = place.locality, !town.isEmpty {
            let query = [town, place.region].compactMap { $0 }.joined(separator: ", ")
            let named = (try? await services.places.searchDestinations(query: query)) ?? []
            let here = CLLocation(latitude: place.latitude, longitude: place.longitude)
            func miles(_ city: Destination) -> CLLocationDistance { here.distance(from: CLLocation(latitude: city.latitude, longitude: city.longitude)) }
            if let city = named.filter({ $0.name.localizedCaseInsensitiveCompare(town) == .orderedSame })
                .min(by: { miles($0) < miles($1) }) {
                router.push(.city(city)); return
            }
        }
        guard let city = try? await services.places.destination(for: place.coordinate) else { return }
        router.push(.city(city))
    }

    /// Takes the place off where you've been: every visit goes, and the ranking with the last one.
    private func removeBeen(_ detail: ExperienceDetail) async {
        guard !deleting else { return }
        deleting = true
        defer { deleting = false }
        actionError = nil
        do {
            for visit in detail.myVisits {
                let result = try await services.ranking.deleteVisit(visitID: visit.id, operationID: UUID(), allowRatingRemoval: true)
                if result.removedRating { library.applyRatingRemoved(experienceID) }
            }
            if detail.myRating != nil, detail.myVisits.isEmpty {
                try await services.ranking.removeRating(experienceID: experienceID, operationID: UUID())
                library.applyRatingRemoved(experienceID)
            }
            await library.refresh()
            library.noteChanged()
            await model?.load()
        } catch { actionError = session.handle(error) }
    }

    private func confirmDeletion(_ action: DetailDeletion) async {
        guard !deleting, let owner = session.userID else { return }
        let name = "detail-pending-delete-\(experienceID.uuidString)"
        deleting = true
        defer { deleting = false }
        actionError = nil
        do {
            try services.storage.write(action, name: name, userID: owner)
            if let visitID = action.visitID {
                let result = try await services.ranking.deleteVisit(visitID: visitID, operationID: action.operationID, allowRatingRemoval: action.lastVisit)
                guard owner == session.userID else { return }
                if result.removedRating { library.applyRatingRemoved(experienceID) }
            } else {
                try await services.ranking.removeRating(experienceID: experienceID, operationID: action.operationID)
                guard owner == session.userID else { return }
                library.applyRatingRemoved(experienceID)
            }
            services.storage.remove(name: name, userID: owner)
            failedDeletion = nil
            await library.refresh()
            library.noteChanged()
            await model?.load()
        } catch {
            guard owner == session.userID else { return }
            if let error = error as? RoamError, error == .lastVisitConfirmationRequired, let visitID = action.visitID {
                services.storage.remove(name: name, userID: owner)
                failedDeletion = nil
                pendingDeletion = DetailDeletion(experienceID: experienceID, visitID: visitID, lastVisit: true)
                await model?.load()
                return
            }
            if let error = error as? RoamError, !error.isRetryable {
                services.storage.remove(name: name, userID: owner)
                failedDeletion = nil
            } else { failedDeletion = action }
            actionError = session.handle(error)
        }
    }

    /// Hands off to Apple Maps; cancelling there leaves Roam unchanged.
    private func openInGoogleMaps(_ detail: ExperienceDetail) {
        var parts = URLComponents(string: "https://www.google.com/maps/dir/")!
        parts.queryItems = [
            URLQueryItem(name: "api", value: "1"),
            URLQueryItem(name: "destination", value: "\(detail.summary.latitude),\(detail.summary.longitude)"),
        ]
        if let url = parts.url { openURL(url) }
    }

    private func openInMaps(_ detail: ExperienceDetail) {
        Task { @MainActor in
            var item: MKMapItem?
            if detail.provider == .mapkit, let raw = detail.summary.providerPlaceID, let identifier = MKMapItem.Identifier(rawValue: raw) {
                item = try? await MKMapItemRequest(mapItemIdentifier: identifier).mapItem
            }
            let mapItem = item ?? {
                let fallback = MKMapItem(placemark: MKPlacemark(coordinate: detail.summary.coordinate))
                fallback.name = detail.summary.name
                return fallback
            }()
            mapItem.openInMaps(launchOptions: [MKLaunchOptionsDirectionsModeKey: MKLaunchOptionsDirectionsModeDefault])
        }
    }
}

extension ReportTarget: Identifiable {
    var id: String { "\(kind)-\(targetID.uuidString)" }
}

private struct DetailDeletion: Codable, Identifiable {
    let operationID: UUID
    let experienceID: UUID
    let visitID: UUID?
    let lastVisit: Bool
    var id: UUID { operationID }
    init(experienceID: UUID, visitID: UUID?, lastVisit: Bool) {
        operationID = UUID(); self.experienceID = experienceID; self.visitID = visitID; self.lastVisit = lastVisit
    }
    var title: String { visitID == nil ? "Remove ranking?" : (lastVisit ? "Delete your last visit?" : "Delete visit?") }
    var buttonTitle: String { visitID == nil ? "Remove ranking" : "Delete visit" }
    var confirmID: String { visitID == nil ? "confirm-remove-ranking" : (lastVisit ? "confirm-delete-last-visit" : "confirm-delete-visit") }
    var message: String {
        if visitID == nil { return "Your visits, notes and photos will stay; your ranking and rating activity will be removed." }
        if lastVisit { return "This deletes the visit, its public note and photos, and its activity. Because it is your last visit, your ranking and rating activity will also be removed." }
        return "This deletes this visit, its public note and photos, and its activity. Other visits stay. Removing the last visit of a ranking requires a separate confirmation."
    }
}

/// Places you plan to go. Stored on your trips, including ones from before places were organized by country;
/// new plans go on a single "Planned" trip that never appears in the app.
/// The upcoming or planning trips a place is on.
enum PlannedPlaces {
    @MainActor static func trips(holding id: UUID, services: AppServices) async -> [String] {
        let today = MyTimeline.today()
        let upcoming = ((try? await services.plans.myTrips()) ?? []).filter { $0.phase(today: today) != .past }
        let details = await services.plans.trips(ids: upcoming.map(\.id))
        return upcoming.filter { details[$0.id]?.places.contains(where: { $0.id == id && $0.isPlanned }) == true }.map(\.name)
    }
}

/// A place page's navigation-bar setup. Over a city's map the city page owns the bar, so the card adds none (a second
/// title and toolbar from the card stopped every button in it from receiving taps).
private struct PlacePageChrome: ViewModifier {
    let enabled: Bool
    let title: String
    @Environment(ConnectionMonitor.self) private var connection

    func body(content: Content) -> some View {
        if enabled {
            content
                // The place's card takes the tab bar's spot and runs to the bottom of the screen.
                .roamTabBar(hidden: true)
                .navigationTitle(title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    // The card over the map names the place; the bar stays clear so the map shows through. Offline the
                    // plain page puts the name there once you scroll.
                    if connection.isOnline { ToolbarItem(placement: .principal) { Color.clear.frame(width: 1, height: 1).accessibilityHidden(true) } }
                }
        } else {
            content
        }
    }
}
