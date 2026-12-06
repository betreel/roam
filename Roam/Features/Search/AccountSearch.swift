import SwiftUI

/// Search 3 of 3: accounts, by name or @handle. Finding people searches everyone, with an Add button on each; picking
/// friends (Send, trip invitations, "went with") searches only your friends and ticks the ones you choose.
struct AccountSearchResults: View {
    let query: String
    /// When set, only your friends are listed and tapping one ticks it.
    var picking: Binding<Set<UUID>>? = nil
    var multiple = false
    var excluding: Set<UUID> = []

    @Environment(AppServices.self) private var services
    @Environment(SessionStore.self) private var session
    @Environment(AppRouter.self) private var router
    @State private var everyone: MemberSearchModel?
    @State private var friends: LoadPhase<[MemberRow]> = .idle
    @State private var friendsCursor: String?
    @State private var paging = false
    @State private var pageError: String?

    private var hasQuery: Bool { !query.trimmingCharacters(in: .whitespaces).isEmpty }

    var body: some View {
        Group {
            if let picking { friendRows(picking) } else { everyoneRows }
        }
        .task(id: query) {
            if picking == nil, !hasQuery { everyone?.query = ""; return }
            if hasQuery { try? await Task.sleep(for: Limits.searchDebounce) }
            guard !Task.isCancelled else { return }
            if picking != nil {
                await loadFriends(query)
            } else {
                if everyone == nil { everyone = MemberSearchModel(services: services) }
                await everyone?.search(query)
            }
        }
    }

    // MARK: Everyone

    @ViewBuilder private var everyoneRows: some View {
        if !hasQuery {
            EmptyView()
        } else if let model = everyone {
            VStack(alignment: .leading, spacing: Theme.Spacing.s) {
                if let message = model.followError {
                    InlineRetryView(message: message, retryTitle: "Dismiss") { model.clearFollowError() }
                }
                switch model.phase {
                case .idle, .loading:
                    SkeletonResults(kind: .people)
                case .failed(let message):
                    InlineRetryView(message: message) { Task { await model.search(query) } }
                case .loaded where model.rows.isEmpty:
                    Text("No one matches \u{201C}\(model.lastQuery)\u{201D}.").font(.subheadline).foregroundStyle(Roam.inkMuted)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityIdentifier("member-no-results")
                case .loaded:
                    VStack(spacing: 0) {
                        ForEach(model.rows) { row in
                            MemberRowView(member: row.member, subtitle: row.friendState == .received ? "Wants to be friends" : nil,
                                          followState: FollowButtonState(row.friendState, pending: model.pendingFollows.contains(row.id)),
                                          onOpen: { router.push(.member(row.id)) },
                                          onToggleFollow: { Task { await model.toggleFollow(row) } })
                            if row.id != model.rows.last?.id { RowSeparator() }
                        }
                    }
                    .roamCard(padding: Theme.Spacing.m)
                    .accessibilityIdentifier("member-results")
                    PaginationFooter(isLoading: model.loadingMore, errorMessage: model.pageError,
                                     hasMore: model.nextCursor != nil && !model.isRefreshing) {
                        Task { await model.loadMore() }
                    }
                }
            }
        } else {
            SkeletonResults(kind: .people)
        }
    }

    // MARK: Your friends

    @ViewBuilder private func friendRows(_ selection: Binding<Set<UUID>>) -> some View {
        switch friends {
        case .idle, .loading:
            SkeletonResults(kind: .people, rows: 3)
        case .failed(let message):
            InlineRetryView(message: message) { Task { await loadFriends(query) } }
        case .loaded(let rows):
            let visible = rows.filter { !excluding.contains($0.id) }
            VStack(spacing: 0) {
                ForEach(visible) { row in
                    let picked = selection.wrappedValue.contains(row.id)
                    Button {
                        if picked { selection.wrappedValue.remove(row.id) }
                        else if multiple { selection.wrappedValue.insert(row.id) }
                        else { selection.wrappedValue = [row.id] }
                    } label: {
                        HStack(spacing: Theme.Spacing.m) {
                            AvatarView(member: row.member, size: 48)
                            VStack(alignment: .leading, spacing: -2) {
                                Text(row.member.displayName).font(.headline).lineLimit(1)
                                Text("@\(row.member.handle)").font(.footnote).foregroundStyle(Roam.inkMuted).lineLimit(1)
                            }
                            Spacer(minLength: 0)
                            // The same round tick as picking places, in the Friends orange.
                            Image(systemName: picked ? "checkmark.circle.fill" : "circle")
                                .font(.title3)
                                .foregroundStyle(picked ? Roam.friends : Roam.inkFaint)
                                // In a touch from the card's edge, as Owner sits on a trip's People card.
                                .padding(.trailing, Theme.Spacing.xs)
                        }
                        .padding(.vertical, Theme.Spacing.s)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(picked ? .isSelected : [])
                    .tapID("pick-friend-\(row.member.handle)")
                    if row.id != visible.last?.id { RowSeparator() }
                }
                if visible.isEmpty && friendsCursor == nil {
                    Text(hasQuery ? "No friends match \u{201C}\(query)\u{201D}." : "No friends to choose")
                        .font(.footnote).foregroundStyle(Roam.inkMuted)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, Theme.Spacing.s)
                }
            }
            .roamCard(padding: Theme.Spacing.m)
            PaginationFooter(isLoading: paging, errorMessage: pageError, hasMore: friendsCursor != nil) {
                Task { await loadFriends(query, cursor: friendsCursor) }
            }
        }
    }

    private func loadFriends(_ search: String, cursor: String? = nil) async {
        guard let userID = session.userID else { return }
        if cursor == nil {
            friends = .loading
            friendsCursor = nil
            pageError = nil
        } else {
            guard !paging else { return }
            paging = true
        }
        defer { if cursor != nil { paging = false } }
        do {
            let page = try await services.social.following(of: userID, query: search, cursor: cursor)
            guard search == query, !Task.isCancelled else { return }
            var rows = cursor == nil ? [] : friends.value ?? []
            var seen = Set(rows.map(\.id))
            rows += page.items.filter { $0.friendState == .friends && seen.insert($0.id).inserted }
            friends = .loaded(rows)
            friendsCursor = page.nextCursor
            pageError = nil
        } catch {
            guard search == query, !Task.isCancelled else { return }
            let message = session.handle(error)
            if cursor == nil { friends = .failed(message) } else { pageError = message }
        }
    }
}

/// Add friends: a back button and the accounts search; before you search, your friend requests. Results carry their own Add,
/// Accept or Friends button, so nothing takes two taps, and any name opens that person's profile.
struct FindPeopleView: View {
    /// Slid up from the Friends tab's search bar: an × closes it and the search starts ready to type.
    var asSheet = false

    @Environment(AppServices.self) private var services
    @Environment(AppRouter.self) private var router
    @Environment(SessionStore.self) private var session
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var requests: FollowListModel?
    @State private var friends: FollowListModel?
    @FocusState private var focused: Bool

    private var hasQuery: Bool { !query.trimmingCharacters(in: .whitespaces).isEmpty }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.Spacing.l) {
                if !hasQuery {
                    requestsRow
                    friendsSection
                }
                AccountSearchResults(query: query)
            }
            .padding(.horizontal, Theme.Spacing.l)
            .padding(.vertical, Theme.Spacing.s)
        }
        .scrollDismissesKeyboard(.interactively)
        .safeAreaInset(edge: .top, spacing: 0) {
            HStack(spacing: Theme.Spacing.s) {
                Button { dismiss() } label: {
                    Image(systemName: asSheet ? "xmark" : "chevron.left").font(.headline).foregroundStyle(Roam.ink).frame(width: 48, height: 48)
                }.tapID("accountsearch.chevron-left")
                .buttonStyle(.plain)
                .floatingBubble(Circle())
                .accessibilityLabel(asSheet ? "Close" : "Back")
                // White glass, the same as Discover's search.
                RoamSearchField(prompt: "Search for friends", text: $query, focus: $focused, style: .glass, identifier: "member-search-field")
                // Offline shows here; the beta's bug button is always right-most.
                OfflineIndicator()
                BugReportButton()
            }
            .padding(.horizontal, Theme.Spacing.l)
            // As a sheet, room under its grab handle so the row doesn't press against the top edge.
            .padding(.top, asSheet ? Theme.Spacing.xl : 0)
            .padding(.bottom, Theme.Spacing.s)
            .background(Roam.paper)
        }
        .background(Roam.paper)
        .toolbar(.hidden, for: .navigationBar)
        .presentationDragIndicator(asSheet ? .visible : .automatic)
        .onAppear {
            // Opened from the Friends tab's search bar: ready to type.
            if asSheet || router.focusFindPeopleSearch {
                router.focusFindPeopleSearch = false
                focused = true
            }
        }
        .task {
            guard let me = session.userID else { return }
            if requests == nil { requests = FollowListModel(userID: me, segment: .requests, service: services.social) }
            if friends == nil { friends = FollowListModel(userID: me, segment: .friends, service: services.social) }
            async let pending: Void = requests?.load(query: "") ?? ()
            async let current: Void = friends?.load(query: "") ?? ()
            _ = await (pending, current)
        }
        .screenIdentifier("find-people")
    }

    /// Before you search, under your requests: everyone you're friends with, each opening their profile.
    @ViewBuilder private var friendsSection: some View {
        if let friends, friends.hasLoaded {
            let rows = friends.rows.filter { $0.friendState == .friends && !$0.isSelf }
            VStack(alignment: .leading, spacing: Theme.Spacing.s) {
                Text("Friends").font(.roamTitle(.title3)).accessibilityAddTraits(.isHeader)
                if rows.isEmpty {
                    Text("Search for people you know to add them.").font(.subheadline).foregroundStyle(Roam.inkMuted)
                } else {
                    VStack(spacing: 0) {
                        ForEach(rows) { row in
                            MemberRowView(member: row.member, subtitle: nil, followState: nil,
                                          onOpen: { router.push(.member(row.id)) }, onToggleFollow: {})
                            if row.id != rows.last?.id { RowSeparator() }
                        }
                        if friends.nextCursor != nil {
                            PaginationFooter(isLoading: friends.loadingMore, errorMessage: friends.pageError, hasMore: true) {
                                Task { await friends.loadMore() }
                            }
                        }
                    }
                    .roamCard(padding: Theme.Spacing.m)
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("friends-list")
        }
    }

    /// Before you search: your friend requests, each with its own Accept. There's no separate requests page.
    @ViewBuilder private var requestsRow: some View {
        let pending = requests?.rows.filter { $0.friendState == .received || $0.friendState == .friends } ?? []
        if let requests, !pending.isEmpty {
            VStack(alignment: .leading, spacing: Theme.Spacing.s) {
                Text("Friend requests").font(.roamTitle(.title3)).accessibilityAddTraits(.isHeader)
                VStack(spacing: 0) {
                    ForEach(pending) { row in
                        MemberRowView(member: row.member, subtitle: row.friendState == .received ? "Wants to be friends" : nil,
                                      followState: FollowButtonState(row.friendState, pending: requests.pendingFollow.contains(row.id)),
                                      onOpen: { router.push(.member(row.id)) },
                                      onToggleFollow: { Task { await requests.apply(row.friendState.primaryAction, to: row); await friends?.load(query: "") } })
                        if row.id != pending.last?.id { RowSeparator() }
                    }
                }
                .roamCard(padding: Theme.Spacing.m)
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("friend-requests")
        }
    }
}
