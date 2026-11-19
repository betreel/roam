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

    func load() async {
        let span = Log.span("load.profile"); defer { span.end() }
        if profile.value == nil { profile = .loading }
        do {
            profile = .loaded(try await services.profiles.publicProfile(userID: userID))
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
/// (photo, name, handle), then their homes, a card of rows (Friends, Passport, Trips, Lists, Sent to you; only the ones
/// that are theirs to show), then their activity. Your own is the Profile tab.
struct ProfileGlobeView: View {
    let userID: UUID
    var isTabRoot = false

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

    private var isSelf: Bool { userID == session.userID }

    var body: some View {
        GlobeSheetLayout(detent: $detent, peekHeight: 72, bottomOverlap: detent == .full ? RoamTabBar.reservedHeight + 16 : 0,
                         headerLabel: profile?.profile.value?.member.displayName ?? "Profile",
                         headerIdentifier: "profile-sheet-header",
                         onRefresh: { await reload() }, floatsWhenPeeking: true,
                         floatingBottomMargin: RoamTabBar.margin, floatingSideMargin: RoamTabBar.sideMargin,
                         collapsesHeaderOnScroll: true, floatingHeight: RoamTabBar.height, peekOpacity: 0,
                         // Tapping the header flips between halfway and fully up.
                         headerTapToggles: detent != .peek,
                         scrollToTopToken: isTabRoot ? router.scrollToTopRequests[.myPlaces] ?? 0 : 0) {
            globe
        } header: {
            header
        } content: {
            content
        }
        .animation(.spring(duration: 0.35), value: detent)
        .navigationTitle(isTabRoot ? "Profile" : profile?.profile.value?.member.displayName ?? "Profile")
        .navigationBarTitleDisplayMode(.inline)
        // Fully up, the standard tab bar is at the bottom; lower down the card's bubble takes its place.
        .roamTabBar(hidden: detent != .full)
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
            if places == nil { places = MyPlacesModel(services: services, ownerID: userID, isSelf: isSelf) }
            if profile == nil {
                let session = session
                profile = ProfileModel(userID: userID, services: services, handle: { session.handle($0) })
            }
            await reload()
        }
        // Tapping Profile in the tab bar: back to its home page, the card halfway with its top showing.
        .onChange(of: router.scrollToTopRequests[.myPlaces]) { _, _ in
            guard isTabRoot else { return }
            withAnimation(.smooth(duration: 0.35)) { detent = .half }
        }
        // Leaving the tab puts the card back halfway, as it opens.
        .onChange(of: router.selectedTab) { _, selected in
            if isTabRoot, selected != .myPlaces { detent = .half }
        }
        .onChange(of: library.revision) { _, _ in if isSelf { Task { await places?.load() } } }
        .onChange(of: session.profile) { _, updated in
            // An edit to your own profile refreshes the header.
            if updated?.id == userID { Task { await profile?.load() } }
        }
        .onChange(of: changes.revision) { _, _ in profile?.activity.apply(changes) }
        .onChange(of: router.path(for: .myPlaces).isEmpty) { _, isRoot in if isTabRoot, isRoot { Task { await reload() } } }
        .screenIdentifier(isTabRoot ? "myplaces-root" : "profile-root")
    }

    private func reload() async {
        async let placesLoad: Void = places?.load() ?? ()
        async let profileLoad: Void = profile?.load() ?? ()
        _ = await (placesLoad, profileLoad)
    }

    // MARK: Toolbar

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        // Back to Discover over the globe on the tab's own page; fully up the tab bar is there instead.
        if isTabRoot && detent != .full {
            ToolbarItem(placement: .topBarLeading) {
                Button { router.selectedTab = .forYou } label: { Image(systemName: "chevron.left") }
                    .accessibilityLabel("Back to Discover")
                    .tapID("myplaces-back")
            }
        }
        // Recentring only matters while the globe is in view.
        if detent != .full {
            ToolbarItem(placement: .topBarLeading) {
                Button { recenterToken += 1 } label: { Image(systemName: "scope") }
                    .accessibilityLabel("Recenter globe")
                    .tapID("recenter-globe")
            }
        }
        ToolbarItem(placement: .principal) { Color.clear.frame(width: 1, height: 1).accessibilityHidden(true) }
        if isSelf {
            ToolbarItem(placement: .topBarTrailing) {
                Button { router.push(.settings) } label: { Image(systemName: "gearshape") }
                    .accessibilityLabel("Settings")
                    .tapID("open-settings")
            }
        } else if let value = profile?.profile.value {
            ToolbarItem(placement: .topBarTrailing) { overflow(value) }
        }
    }

    private func overflow(_ value: PublicProfile) -> some View {
        Menu {
            Button { Task { if await profile?.setMute(!value.relationship.isMuted) == true { changes.markFeedStale() } } } label: {
                Label(value.relationship.isMuted ? "Unmute" : "Mute", systemImage: value.relationship.isMuted ? "speaker.wave.2" : "speaker.slash")
            }
            .tapID("profile-mute")
            Button(role: .destructive) { confirmingBlock = true } label: { Label("Block", systemImage: "hand.raised") }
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

    /// Who it is, there at every height: their picture, name and handle. Lowered to a bubble, just the picture and name.
    @ViewBuilder private var header: some View {
        let member = profile?.profile.value?.member
        let peeking = detent == .peek
        HStack(spacing: Theme.Spacing.m) {
            if let member {
                AvatarView(member: member, size: peeking ? 36 : 56)
                VStack(alignment: .leading, spacing: 0) {
                    Text(member.displayName).font(peeking ? .headline : .roamTitle()).foregroundStyle(peeking ? .white : Roam.ink)
                        .lineLimit(1)
                    if !peeking {
                        Text("@\(member.handle)").font(.subheadline).foregroundStyle(Roam.inkMuted).lineLimit(1)
                    }
                }
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.isHeader)
            } else {
                Circle().fill(Roam.fill).frame(width: peeking ? 36 : 56, height: peeking ? 36 : 56)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, peeking ? Theme.Spacing.m : 0)
        .frame(maxWidth: .infinity, minHeight: peeking ? RoamTabBar.height : nil, alignment: .leading)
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
                    VStack(alignment: .leading, spacing: Theme.Spacing.m) {
                        if !value.bio.isEmpty { Text(value.bio).font(.body).foregroundStyle(Roam.ink) }
                        if value.relationship.isSelf {
                            Button { router.push(.editProfile) } label: { PillLabel(title: "Edit profile", systemImage: "pencil") }
                                .buttonStyle(PillButtonStyle())
                                .tapID("profile-edit")
                        } else {
                            relationshipActions(value, model: profile)
                        }
                        if let error = profile.actionError {
                            InlineRetryView(message: error, retryTitle: "Dismiss") { profile.actionError = nil }
                        }
                    }
                    if let places {
                        HomeCitiesCard(homes: places.homeCities, ownerID: isSelf ? nil : userID,
                                       onRemove: isSelf ? { city in Task { await places.setHome(city, present: false) } } : nil)
                    }
                    rows(value, model: profile)
                    ProfileActivitySection(value: value, activity: profile.activity)
                }
            }
        } else {
            SkeletonList(rows: 3)
        }
    }

    private func relationshipActions(_ value: PublicProfile, model: ProfileModel) -> some View {
        let relationship = value.relationship
        return HStack(spacing: Theme.Spacing.m) {
            FollowButton(state: FollowButtonState(relationship.friendState, pending: model.followPending), name: value.member.displayName) {
                Task { if await model.toggleFollow() { changes.markFeedStale() } }
            }
            if relationship.isMuted {
                Label("Muted", systemImage: "speaker.slash").font(.footnote).foregroundStyle(Roam.inkMuted)
                    .accessibilityIdentifier("profile-muted")
            }
        }
    }

    /// Friends, Passport, then (your own) Trips, Lists and Sent to you; on someone else's, the lists they've shared with you.
    private func rows(_ value: PublicProfile, model: ProfileModel) -> some View {
        VStack(spacing: 0) {
            SocialNavigationRow(title: "Friends", symbol: "person.2") {
                // Your own friends are on Add friends, under your requests; anyone else's are a plain list.
                router.push(value.relationship.isSelf ? .findPeople : .followGraph(userID, .friends))
            }
            .accessibilityIdentifier("profile-friends")
            RowSeparator()
            // Anyone's passport opens; it only counts the logs you're allowed to see.
            SocialNavigationRow(title: "Passport", symbol: "book.closed") {
                router.push(.passport(ownerID: userID, name: value.member.displayName))
            }
            .accessibilityIdentifier("profile-passport")
            if value.relationship.isSelf {
                RowSeparator()
                SocialNavigationRow(title: "Trips", symbol: "airplane") { router.push(.trips) }
                    .accessibilityIdentifier("profile-trips")
                RowSeparator()
                SocialNavigationRow(title: "Lists", symbol: "list.bullet") { router.push(.lists) }
                    .accessibilityIdentifier("profile-lists")
                RowSeparator()
                SocialNavigationRow(title: "Sent to you", symbol: "paperplane") { router.push(.receivedShares) }
                    .accessibilityIdentifier("open-received-shares")
            } else {
                ForEach(model.sharedLists) { list in
                    RowSeparator()
                    SocialNavigationRow(title: list.title, symbol: "list.bullet") { router.push(.list(list.id)) }
                }
            }
        }
        .roamCard(padding: Theme.Spacing.m)
    }

    // MARK: Globe

    /// The Earth, with their countries filled in and their places as dots: green where they've been, blue where you're
    /// going (on your own), yellow what's saved. Spin and zoom it freely.
    @ViewBuilder private var globe: some View {
        if let places, places.hasLoaded {
            let pins = places.pins
            GlobeMapView(pins: pins.map { MapPin(id: $0.id.uuidString, name: $0.experience.name, category: nil, latitude: $0.experience.latitude, longitude: $0.experience.longitude) },
                         shadedCountryCodes: Set(PlaceMapItem.countryTints(pins).keys),
                         focusRegion: nil,
                         focusToken: recenterToken,
                         onSelectPin: { pin in if let id = UUID(uuidString: pin.id) { router.push(.experience(id)) } },
                         globeCenter: PlaceMapItem.startingRegion(pins).center,
                         countryTints: PlaceMapItem.countryTints(pins),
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

    var body: some View {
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
                // The same gap between logs as the Friends tab.
                VStack(spacing: Theme.Spacing.xl) {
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
