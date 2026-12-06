import MapKit
import SwiftUI

/// Someone's profile header, friendship, shared lists and activity, shared by the card's header and its content.
@MainActor
@Observable
final class ProfileModel {
    let userID: UUID
    private(set) var profile: LoadPhase<PublicProfile> = .idle
    private(set) var sharedLists: [PlaceList] = []
    private(set) var activity: FeedModel
    private(set) var followPending = false
    private(set) var safetyPending = false
    var actionError: String?

    private let services: AppServices
    private let handle: (Error) -> String

    init(userID: UUID, services: AppServices, handle: @escaping (Error) -> String) {
        self.userID = userID
        self.services = services
        self.handle = handle
        let feed = services.feed, plans = services.plans
        activity = FeedModel(service: feed, notifications: services.notifications,
                             fetchPlacePhotos: { await plans.refreshGoogleDetails(experienceIDs: $0) },
                             source: { try await feed.profileActivity(userID: userID, cursor: $0) })
    }

    /// Where your own profile is kept on the phone (account storage, so signing out removes it).
    private static let savedOwn = "own-public-profile"

    func load() async {
        let span = Log.span("load.profile"); defer { span.end() }
        // Your own profile opens on the copy kept on the phone (offline, too) while the fresh one loads.
        let isOwn = services.offline.userID == userID
        if profile.value == nil, isOwn, let saved = services.storage.read(PublicProfile.self, name: Self.savedOwn, userID: userID) {
            profile = .loaded(saved)
        }
        if profile.value == nil { profile = .loading }
        do {
            let fresh = try await services.profiles.publicProfile(userID: userID)
            profile = .loaded(fresh)
            if isOwn { try? services.storage.write(fresh, name: Self.savedOwn, userID: userID) }
        } catch {
            let message = handle(error)
            if profile.value == nil { profile = .failed(message) }
        }
        async let posts: Void = activity.refresh()
        let shares = (try? await services.plans.sharedWithMe()) ?? []
        var seen = Set<UUID>()
        sharedLists = shares.compactMap(\.list).filter { $0.owner.id == userID && seen.insert($0.id).inserted }
        await posts
    }

    func toggleFollow() async -> Bool {
        guard !followPending, case .loaded(var current) = profile else { return false }
        let action = current.relationship.friendState.primaryAction
        let before = current
        followPending = true
        defer { followPending = false }
        current.relationship.friendState = current.relationship.friendState.applying(action)
        profile = .loaded(current)
        do {
            let persisted = try await services.social.friendAction(userID: userID, action: action)
            current.relationship.friendState = persisted
            if persisted == .friends && before.relationship.friendState != .friends {
                current.followingCount += 1
                current.followerCount += 1
            } else if persisted != .friends && before.relationship.friendState == .friends {
                current.followingCount = max(0, current.followingCount - 1)
                current.followerCount = max(0, current.followerCount - 1)
            }
            profile = .loaded(current)
            actionError = nil
            return true
        } catch {
            profile = .loaded(before)
            actionError = handle(error)
            return false
        }
    }

    func setMute(_ muted: Bool) async -> Bool {
        safetyPending = true
        defer { safetyPending = false }
        do {
            try await services.social.setMute(userID: userID, muted: muted)
            if case .loaded(var current) = profile { current.relationship.isMuted = muted; profile = .loaded(current) }
            actionError = nil
            return true
        } catch {
            actionError = handle(error)
            return false
        }
    }

    func block() async -> Bool {
        safetyPending = true
        defer { safetyPending = false }
        do {
            try await services.social.setBlock(userID: userID, blocked: true)
            return true
        } catch {
            actionError = handle(error)
            return false
        }
    }
}

/// The Profile tab's root: your own profile on the globe.
struct MyPlacesRootView: View {
    @Environment(SessionStore.self) private var session

    var body: some View {
        if let me = session.userID {
            ProfileGlobeView(userID: me, isTabRoot: true)
        } else {
            Color.black.ignoresSafeArea()
        }
    }
}

/// Your own profile pushed on a stack (from a notification, say): the same as the Profile tab.
struct OwnProfileView: View {
    @Environment(SessionStore.self) private var session

    var body: some View {
        if let me = session.userID { ProfileGlobeView(userID: me) } else { ProgressView() }
    }
}

/// Anyone's profile: a satellite globe of their places, with a swipe-up card over it. The card leads with who they are
/// (photo, name, handle; the edit icon beside your name, or their friendship button at the right), then a card of rows (Friends, Lists,
/// Passport, Trips, Sent to you; only the ones that are theirs to show), their homes, then their activity. Your own is the Profile tab.
struct ProfileGlobeView: View {
    let userID: UUID
    var isTabRoot = false

    @Environment(ConnectionMonitor.self) private var connection

    @Environment(AppServices.self) private var services
    @Environment(SessionStore.self) private var session
    @Environment(AppRouter.self) private var router
    @Environment(LibraryStore.self) private var library
    @Environment(ActivityChangeStore.self) private var changes
    @State private var places: MyPlacesModel?
    @State private var profile: ProfileModel?
    @State private var detent = GlobeSheetDetent.half
    @State private var recenterToken = 0
    @State private var confirmingBlock = false
    @State private var reportTarget: ReportTarget?
    @State private var globeBuilt = false

    private var isSelf: Bool { userID == session.userID }
    /// Where the card goes back to: halfway over the globe, or fully up offline (there's no globe).
    private var restingDetent: GlobeSheetDetent { connection.isOnline ? .half : .full }
    /// Swiped all the way down, the card steps out of the way and the tab bar shows (on someone else's, the tab you opened
    /// them from, such as Friends). Swiping up on the tab bar brings it back; on the Profile tab, so does tapping Profile.
    private var tucked: Bool { detent == .peek }
    /// While swiped away, how far a swipe up on the tab bar has lifted the card (it rises with the finger). Only the
    /// profile on screen follows it.
    private var lift: CGFloat {
        guard tucked, router.path(for: router.selectedTab).last == (isTabRoot ? nil : AppRoute.member(userID)),
              !isTabRoot || router.selectedTab == .myPlaces else { return 0 }
        return router.tabBarLift
    }

    var body: some View {
        GlobeSheetLayout(detent: $detent, peekHeight: 72, bottomOverlap: detent == .full ? RoamTabBar.reservedHeight + 16 : 0,
                         headerLabel: profile?.profile.value?.member.displayName ?? "Profile",
                         headerIdentifier: "profile-sheet-header",
                         onRefresh: { await reload() }, floatsWhenPeeking: true,
                         floatingBottomMargin: RoamTabBar.margin, floatingSideMargin: RoamTabBar.sideMargin,
                         collapsesHeaderOnScroll: true, floatingHeight: RoamTabBar.height, peekOpacity: 0,
                         // Tapping the lowered bubble brings the card halfway. Higher up the header holds buttons (edit, the
                         // friendship button), so a tap there is theirs and dragging moves the card.
                         headerTapToggles: detent == .peek,
                         // Your own, swiped all the way down, steps aside for the tab bar; tapping Profile brings it back.
                         cardHidden: tucked,
                         locksFull: !connection.isOnline,
                         rowTitle: rowTitle,
                         rowTrailing: isSelf ? AnyView(offlineSettingsButton) : nil,
                         scrollToTopToken: isTabRoot ? router.scrollToTopRequests[.myPlaces] ?? 0 : 0,
                         externalLift: { lift }) {
            globe
        } header: {
            header
        } content: {
            content
        }
        .animation(.spring(duration: 0.35), value: detent)
        .onChange(of: connection.isOnline, initial: true) { _, online in
            if !online { detent = .full }
        }
        .navigationTitle(isTabRoot ? "Profile" : profile?.profile.value?.member.displayName ?? "Profile")
        .navigationBarTitleDisplayMode(.inline)
        // Fully up, the standard tab bar is at the bottom. Halfway it steps aside for the card. Swiped all the way down,
        // your own card goes and the tab bar comes back (Profile in it raises the card again); someone else's lowers to
        // a bubble with their name.
        .roamTabBar(hidden: !(detent == .full || tucked))
        .toolbarBackground(.hidden, for: .navigationBar)
        .toolbar { toolbar }
        .confirmationDialog("Block @\(profile?.profile.value?.member.handle ?? "")?", isPresented: $confirmingBlock, titleVisibility: .visible) {
            Button("Block", role: .destructive) { Task { await block() } }
                .tapID("confirm-block")
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("You'll stop being friends and won't see each other's profiles, posts, lists, photos or comments. Unblocking later doesn't restore follows.")
        }
        .sheet(item: $reportTarget) { target in ReportSheet(target: target, title: "Report this person") }
        .task {
            // Out of sight behind Discover at launch, the Profile tab reads last time's places off the main thread.
            let hidden = isTabRoot && router.selectedTab != .myPlaces
            if places == nil { places = MyPlacesModel(services: services, ownerID: userID, isSelf: isSelf, restoringSaved: !hidden) }
            if profile == nil {
                let session = session
                profile = ProfileModel(userID: userID, services: services, handle: { session.handle($0) })
            }
            await places?.restoreSaved()
            // The globe's shading (which landmass each place is on) is worked out off the main thread first; it's kept, so
            // building the globe just reads it.
            if !globeBuilt, let places, places.hasLoaded {
                let span = Log.span("globe.prepare_shading", ["places": "\(places.pins.count)"])
                let pins = places.pins, countries = places.savedCountries, regions = places.savedRegions
                await Task.detached(priority: .userInitiated) {
                    let tints = PlaceMapItem.tints(pins, savedCountries: countries, savedRegions: regions)
                    _ = CountryGeometry.shared.polygons(for: Set(tints.keys))
                }.value
                span.end()
            }
            // Built behind Discover at launch, the globe comes a moment after the rest of the tab, so the two aren't built
            // in the same frame.
            if !globeBuilt, hidden { try? await Task.sleep(for: .milliseconds(150)) }
            globeBuilt = true
            // The Profile tab waits for Discover at launch unless it's the tab that's open.
            if isTabRoot, router.selectedTab != .myPlaces { await services.launchOrder.afterDiscover() }
            await reload()
        }
        // Tapping Profile in the tab bar: back to its home page, the card halfway with its top showing (also how a card
        // swiped away comes back).
        .onChange(of: router.scrollToTopRequests[.myPlaces]) { _, _ in
            guard isTabRoot else { return }
            withAnimation(.smooth(duration: 0.35)) { detent = restingDetent }
        }
        // Swiping up on the tab bar while the card is swiped away brings it back halfway.
        .onChange(of: router.tabBarSwipeUps[router.selectedTab]) { _, _ in
            guard tucked, router.path(for: router.selectedTab).last == (isTabRoot ? nil : AppRoute.member(userID)),
                  !isTabRoot || router.selectedTab == .myPlaces else { return }
            withAnimation(.smooth(duration: 0.35)) { detent = restingDetent }
        }
        // Leaving the tab puts the card back halfway, as it opens.
        .onChange(of: router.selectedTab) { _, selected in
            if isTabRoot, selected != .myPlaces { detent = restingDetent }
        }
        .onChange(of: library.revision) { _, _ in if isSelf { Task { await places?.load() } } }
        .onChange(of: session.profile) { old, updated in
            // An edit to your own profile refreshes the header. Opening the app swaps the saved profile for the server's
            // copy; that's only an edit if something you see changed.
            guard let updated, updated.id == userID, let old else { return }
            if old.summary != updated.summary || old.bio != updated.bio || old.homeCity != updated.homeCity {
                Task { await profile?.load() }
            }
        }
        .onChange(of: changes.revision) { _, _ in profile?.activity.apply(changes) }
        .screenIdentifier(isTabRoot ? "myplaces-root" : "profile-root")
    }

    private func reload() async {
        async let placesLoad: Void = places?.load() ?? ()
        async let profileLoad: Void = profile?.load() ?? ()
        _ = await (placesLoad, profileLoad)
    }

    // MARK: Toolbar

    /// The same round button as the checkmark on a friend's card, filled like the card of rows under it (Friends,
    /// Lists, Passport) rather than grey. Edit profile is the first row in Settings.
    private var settingsButton: some View {
        Button { router.push(.settings) } label: {
            Image(systemName: "gearshape")
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(Roam.ink)
                .frame(width: 36, height: 36)
                // As `roamCard`: nearly solid on the see-through card, solid once it's fully up.
                .background(Circle().fill(detent == .full ? Theme.raisedCard : Theme.raisedCard.opacity(0.85)))
                .frame(minWidth: Theme.minimumHitTarget, minHeight: Theme.minimumHitTarget)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Settings")
        .tapID("open-settings")
    }

    private var backAndRecenter: some View {
        HStack(spacing: 0) {
            Button { router.selectedTab = .forYou } label: {
                Image(systemName: "chevron.left").font(.system(size: 14, weight: .medium))
                    .frame(width: 48, height: OfflineIndicator.size).contentShape(Rectangle())
            }
            .accessibilityLabel("Back to Discover")
            .tapID("myplaces-back")
            Button { recenterToken += 1 } label: {
                Image(systemName: "scope").font(.system(size: 14, weight: .medium))
                    .frame(width: 48, height: OfflineIndicator.size).contentShape(Rectangle())
            }
            .accessibilityLabel("Recenter globe")
            .tapID("recenter-globe")
        }
        .buttonStyle(.plain)
        .foregroundStyle(Roam.ink)
        .padding(.horizontal, Theme.Spacing.xs)
        .floatingBubble(Capsule())
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        // Back to Discover and recenter over the globe on the tab's own page, with the card halfway or lowered all the
        // way; fully up the tab bar is there instead. A glass pill as tall as the offline circle.
        if isTabRoot && detent != .full {
            if #available(iOS 26.0, *) {
                ToolbarItem(placement: .topBarLeading) { backAndRecenter }
                    .sharedBackgroundVisibility(.hidden)
            } else {
                ToolbarItem(placement: .topBarLeading) { backAndRecenter }
            }
        }
        // Recentring only matters while the globe is in view.
        if !isTabRoot && detent != .full {
            ToolbarItem(placement: .topBarLeading) {
                // A square icon, so on its own (the card swiped away) its glass is a circle like the gear's.
                Button { recenterToken += 1 } label: { Image(systemName: "scope").frame(width: 24, height: 24) }
                    .accessibilityLabel("Recenter globe")
                    .tapID("recenter-globe")
            }
        }
        if connection.isOnline { ToolbarItem(placement: .principal) { Color.clear.frame(width: 1, height: 1).accessibilityHidden(true) } }
        if !isSelf, let value = profile?.profile.value {
            ToolbarItem(placement: .topBarTrailing) { overflow(value) }
        }
    }

    private func overflow(_ value: PublicProfile) -> some View {
        Menu {
            Button { Task { if await profile?.setMute(!value.relationship.isMuted) == true { changes.markFeedStale() } } } label: {
                Label(value.relationship.isMuted ? "Unmute" : "Mute", systemImage: value.relationship.isMuted ? "speaker.wave.2" : "speaker.slash")
            }
            .tapID("profile-mute")
            // The same colour as Mute and Report; the confirmation that follows is where it's marked as serious.
            Button { confirmingBlock = true } label: { Label("Block", systemImage: "hand.raised") }
                .tapID("profile-block")
            Button { reportTarget = .member(userID) } label: { Label("Report", systemImage: "flag") }
                .tapID("profile-report")
        } label: {
            Image(systemName: "ellipsis").accessibilityLabel("More")
        }
        .disabled(profile?.safetyPending == true)
        .accessibilityIdentifier("profile-overflow")
    }

    private func block() async {
        guard await profile?.block() == true else { return }
        changes.markFeedStale()
        // The blocked profile is no longer visible; return to where it was opened.
        let tab = router.selectedTab
        var path = router.path(for: tab)
        if path.last == .member(userID) { path.removeLast(); router.binding(for: tab).wrappedValue = path }
    }

    // MARK: Card

    /// Who it is, there at every height: their picture, name and handle, with the edit icon beside your own. Lowered to a
    /// bubble, it's the picture and name centred under a small grab pill, so it's clear it swipes up.
    /// Offline, the picture and name in the floating row at the top.
    private var rowTitle: AnyView? {
        guard let member = profile?.profile.value?.member else { return nil }
        // The same sizes as the header online.
        return AnyView(HStack(spacing: Theme.Spacing.m) {
            AvatarView(member: member, size: 56)
            VStack(alignment: .leading, spacing: -4) {
                Text(member.displayName).font(.roamTitle()).foregroundStyle(Roam.ink).lineLimit(1).minimumScaleFactor(0.8)
                    .accessibilityAddTraits(.isHeader)
                Text("@\(member.handle)").font(.subheadline).foregroundStyle(Roam.inkMuted).lineLimit(1)
            }
        })
    }

    /// Offline, the settings cog beside the offline circle, the same size and glass.
    private var offlineSettingsButton: some View {
        Button { router.push(.settings) } label: {
            Image(systemName: "gearshape").font(.system(size: 15, weight: .semibold)).foregroundStyle(Roam.ink)
                .frame(width: OfflineIndicator.size, height: OfflineIndicator.size)
        }
        .buttonStyle(.plain)
        .floatingBubble(Circle())
        .accessibilityLabel("Settings")
        .tapID("open-settings-offline")
    }

    @ViewBuilder private var header: some View {
        let member = profile?.profile.value?.member
        if detent == .peek {
            // Just the words, centred ("Your profile", or their name), with the grab pill along the top edge.
            ZStack {
                if let member {
                    Text(isSelf ? "Your profile" : member.displayName)
                        .font(.headline).foregroundStyle(.white).lineLimit(1)
                        .padding(.horizontal, Theme.Spacing.l)
                }
                Capsule().fill(.white.opacity(0.45)).frame(width: 36, height: 4)
                    .frame(maxHeight: .infinity, alignment: .top)
                    .padding(.top, 5)
                    .accessibilityHidden(true)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if !connection.isOnline {
            // Offline your picture, name and settings are in the floating row at the top.
            EmptyView()
        } else {
            HStack(spacing: Theme.Spacing.m) {
                if let member {
                    AvatarView(member: member, size: 56)
                    // The handle tucked close under the name.
                    VStack(alignment: .leading, spacing: -4) {
                        Text(member.displayName).font(.roamTitle()).foregroundStyle(Roam.ink).lineLimit(1)
                            .accessibilityAddTraits(.isHeader)
                        HStack(spacing: Theme.Spacing.xs) {
                            Text("@\(member.handle)").lineLimit(1)
                            if profile?.profile.value?.relationship.isMuted == true {
                                Text("·")
                                Label("Muted", systemImage: "speaker.slash").labelStyle(.titleAndIcon)
                                    .accessibilityIdentifier("profile-muted")
                            }
                        }
                        .font(.subheadline).foregroundStyle(Roam.inkMuted)
                    }
                } else {
                    Circle().fill(Roam.fill).frame(width: 56, height: 56)
                }
                Spacer(minLength: 0)
                // Your settings cog, or someone else's friendship button, at the right edge, level with the picture.
                if isSelf {
                    settingsButton
                } else if let value = profile?.profile.value, let model = profile {
                    FollowButton(state: FollowButtonState(value.relationship.friendState, pending: model.followPending),
                                 name: value.member.displayName, checkmarkWhenFriends: true) {
                        Task { if await model.toggleFollow() { changes.markFeedStale() } }
                    }
                    .fixedSize()
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder private var content: some View {
        if let profile {
            switch profile.profile {
            case .idle, .loading:
                SkeletonList(rows: 3)
            case .failed(let message):
                EmptyStateView(systemImage: "person.crop.circle.badge.exclamationmark", title: "Profile unavailable", message: message,
                               primaryTitle: "Try again", primaryAction: { Task { await reload() } })
            case .loaded(let value):
                VStack(alignment: .leading, spacing: Theme.Spacing.xl) {
                    if !value.bio.isEmpty || profile.actionError != nil {
                        VStack(alignment: .leading, spacing: Theme.Spacing.m) {
                            if !value.bio.isEmpty { Text(value.bio).font(.body).foregroundStyle(Roam.ink) }
                            if let error = profile.actionError {
                                InlineRetryView(message: error, retryTitle: "Dismiss") { profile.actionError = nil }
                            }
                        }
                    }
                    // Logs saved offline: waiting to send, or sent and waiting to be ranked.
                    if isSelf { OfflineLogsCard() }
                    rows(value, model: profile)
                    if let places {
                        HomeCitiesCard(homes: places.homeCities, ownerID: isSelf ? nil : userID,
                                       onRemove: isSelf ? { city in Task { await places.setHome(city, present: false) } } : nil)
                    }
                    ProfileActivitySection(value: value, activity: profile.activity)
                }
            }
        } else {
            SkeletonList(rows: 3)
        }
    }

    /// Friends, Lists, Passport, Trips, Sent to you on your own; on someone else's, Friends, Lists (the ones they've shared
    /// with you, when there are any), then Passport.
    private func rows(_ value: PublicProfile, model: ProfileModel) -> some View {
        VStack(spacing: 0) {
            SocialNavigationRow(title: "Friends", symbol: "person.2.fill", tint: Roam.friends) {
                // Your own friends are on Add friends, under your requests; anyone else's are a plain list.
                router.push(value.relationship.isSelf ? .findPeople : .followGraph(userID, .friends))
            }
            .accessibilityIdentifier("profile-friends")
            if value.relationship.isSelf {
                RowSeparator()
                SocialNavigationRow(title: "Lists", symbol: "list.bullet", tint: PlaceState.wishlist.markerColor) { router.push(.lists) }
                    .accessibilityIdentifier("profile-lists")
            } else {
                // The lists they've shared with you, as one Lists row like your own (an empty page when there are none).
                RowSeparator()
                SocialNavigationRow(title: "Lists", symbol: "list.bullet", tint: PlaceState.wishlist.markerColor) {
                    router.push(.sharedLists(name: value.member.displayName, lists: model.sharedLists))
                }
                .accessibilityIdentifier("profile-lists")
            }
            RowSeparator()
            // Anyone's passport opens; it only counts the logs you're allowed to see.
            SocialNavigationRow(title: "Passport", symbol: "book.closed.fill", tint: PlaceState.visited.markerColor) {
                router.push(.passport(ownerID: userID, name: value.member.displayName))
            }
            .accessibilityIdentifier("profile-passport")
            if value.relationship.isSelf {
                RowSeparator()
                SocialNavigationRow(title: "Trips", symbol: PlaceState.planned.markerSymbol, tint: PlaceState.planned.markerColor) { router.push(.trips) }
                    .accessibilityIdentifier("profile-trips")
                RowSeparator()
                SocialNavigationRow(title: "Sent to you", symbol: "paperplane", tint: .indigo) { router.push(.receivedShares) }
                    .accessibilityIdentifier("open-received-shares")
            } else if value.relationship.friendState == .friends {
                // A friend's: their trips (not private among friends), and everything you've sent each other.
                RowSeparator()
                SocialNavigationRow(title: "Trips", symbol: PlaceState.planned.markerSymbol, tint: PlaceState.planned.markerColor) {
                    router.push(.tripsWith(userID, name: value.member.displayName))
                }
                .accessibilityIdentifier("profile-trips")
                RowSeparator()
                SocialNavigationRow(title: "Shared", symbol: "paperplane", tint: .indigo) {
                    router.push(.sharedBetween(userID, name: value.member.displayName))
                }
                .accessibilityIdentifier("profile-shared-between")
            }
        }
        .roamCard(padding: Theme.Spacing.m)
    }

    // MARK: Globe

    /// Where the globe first faces: their places, or with none yet (someone new), their home city rather than the
    /// middle of the map.
    private func globeCenter(pins: [PlaceMapItem], homes: [Destination]) -> CLLocationCoordinate2D {
        if pins.isEmpty, let home = homes.first(where: { $0.latitude != 0 || $0.longitude != 0 }) { return home.coordinate }
        return PlaceMapItem.startingRegion(pins).center
    }

    /// The Earth, with their countries filled in and their places as dots: green where they've been, blue where you're
    /// going (on your own), yellow what's saved. Spin and zoom it freely.
    @ViewBuilder private var globe: some View {
        if let places, places.hasLoaded, globeBuilt {
            let pins = places.pins
            let tints = PlaceMapItem.tints(pins, savedCountries: places.savedCountries, savedRegions: places.savedRegions)
            GlobeMapView(pins: pins.map { MapPin(id: $0.id.uuidString, name: $0.experience.name, category: nil, latitude: $0.experience.latitude, longitude: $0.experience.longitude) },
                         shadedCountryCodes: Set(tints.keys),
                         focusRegion: nil,
                         focusToken: recenterToken,
                         onSelectPin: { pin in if let id = UUID(uuidString: pin.id) { router.push(.experience(id)) } },
                         globeCenter: globeCenter(pins: pins, homes: places.homeCities),
                         countryTints: tints,
                         pinTints: Dictionary(uniqueKeysWithValues: pins.map { ($0.id.uuidString, UIColor($0.state.markerColor)) }))
                .mapAccessibility(isSelf ? "Globe of the places you've been, planned and saved" : "Globe of their places",
                                  identifier: "myplaces-map")
        } else {
            Color.black
        }
    }
}

/// Someone's logs, newest first, as the same cards as the Friends tab.
private struct ProfileActivitySection: View {
    let value: PublicProfile
    let activity: FeedModel

    @Environment(ActivityChangeStore.self) private var changes
    @Environment(ConnectionMonitor.self) private var connection

    var body: some View {
        // Offline with nothing loaded, the whole section stays out (an extra you'd never miss).
        if !connection.isOnline && activity.items.isEmpty { EmptyView() } else { section }
    }

    private var section: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.m) {
            Text("Activity").font(.roamTitle(.title3)).accessibilityAddTraits(.isHeader)
            if !activity.hasLoaded && activity.isLoading {
                SkeletonList(rows: 2)
            } else if let error = activity.error, activity.items.isEmpty {
                InlineRetryView(message: error) { Task { await activity.refresh() } }
            } else if activity.items.isEmpty {
                Text(value.relationship.isSelf ? "Places you log appear here."
                                               : "\(value.member.displayName) hasn't shared anything you can see yet.")
                    .font(.subheadline).foregroundStyle(Theme.secondaryText)
                    .accessibilityIdentifier("profile-activity-empty")
            } else {
                // The same gap between logs as the Friends tab. Lazy, like the Friends tab, so only the cards in view are
                // built: the Profile tab is built behind Discover at launch, and building every card at once froze it.
                LazyVStack(spacing: Theme.Spacing.xl) {
                    ForEach(activity.items) { item in
                        FeedCard(item: item, likePending: activity.likePending.contains(item.id),
                                 onLike: { liked in
                            Task {
                                await activity.setLike(item.id, liked: liked)
                                if let updated = activity.items.first(where: { $0.id == item.id }) { changes.publish(updated) }
                            }
                        })
                    }
                }
                if activity.nextCursor != nil || activity.pageError != nil {
                    PaginationFooter(isLoading: activity.loadingMore, errorMessage: activity.pageError, hasMore: false) {
                        Task { await activity.loadMore() }
                    }
                    if activity.pageError == nil {
                        Button(activity.loadingMore ? "Loading…" : "Show more posts") { Task { await activity.loadMore() } }
                            .disabled(activity.loadingMore)
                            .frame(minHeight: Theme.minimumHitTarget)
                            .tapID("profile-activity-more")
                    }
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("profile-activity")
    }
}
