import Foundation
import Observation
import SwiftUI

/// Visit-backed public memories for one experience. They outlive rating activity, so removing a
/// ranking keeps notes/photos reachable here. Refresh failure keeps the acknowledged page.
@MainActor
@Observable
final class PublicMemoriesModel {
    let experienceID: UUID
    private(set) var memories: [PublicMemory] = []
    private(set) var hasLoaded = false
    private(set) var isLoading = false
    private(set) var loadingMore = false
    private(set) var error: String?
    /// The first load got no answer because the connection is down; the place page leaves this card out until it's back.
    private(set) var unreachable = false
    private(set) var pageError: String?
    private(set) var nextCursor: String?
    private(set) var authError: RoamError?
    private let service: any MemoryService
    private let friendID: UUID?
    private var generation = 0

    init(experienceID: UUID, service: any MemoryService, friendID: UUID? = nil) {
        self.experienceID = experienceID
        self.service = service
        self.friendID = friendID
    }

    func load() async {
        generation += 1
        let token = generation
        isLoading = true
        loadingMore = false
        defer { if token == generation { isLoading = false } }
        do {
            let page = try await fetchPage(cursor: nil)
            guard token == generation, !Task.isCancelled else { return }
            memories = page.items
            nextCursor = page.nextCursor
            hasLoaded = true
            error = nil
            unreachable = false
            pageError = nil
        } catch {
            guard token == generation, !(error is CancellationError) else { return }
            record(error)
        }
    }

    func loadMore() async {
        guard !loadingMore, !isLoading, let cursor = nextCursor else { return }
        let token = generation
        loadingMore = true
        defer { if token == generation { loadingMore = false } }
        do {
            let page = try await fetchPage(cursor: cursor)
            guard token == generation, nextCursor == cursor, !Task.isCancelled else { return }
            var seen = Set(memories.map(\.id))
            memories += page.items.filter { seen.insert($0.id).inserted }
            nextCursor = page.nextCursor
            pageError = nil
        } catch {
            guard token == generation, !(error is CancellationError) else { return }
            if discardUnavailableFriendVisits(error) { return }
            pageError = error.roamMessage
            if let error = error as? RoamError, error == .sessionExpired || error == .notSignedIn { authError = error }
        }
    }

    private func record(_ error: Error) {
        if discardUnavailableFriendVisits(error) { return }
        self.error = error.roamMessage
        unreachable = !hasLoaded && error.isConnectionProblem
        if let error = error as? RoamError, error == .sessionExpired || error == .notSignedIn { authError = error }
    }

    private func fetchPage(cursor: String?) async throws -> Page<PublicMemory> {
        if let friendID {
            return try await service.friendPlaceMemories(experienceID: experienceID, friendID: friendID, cursor: cursor)
        }
        return try await service.publicMemories(experienceID: experienceID, cursor: cursor)
    }

    private func discardUnavailableFriendVisits(_ error: Error) -> Bool {
        guard friendID != nil, let problem = error as? RoamError,
              problem == .notFound || problem == .forbidden else { return false }
        memories = []
        nextCursor = nil
        pageError = nil
        self.error = "These visits are no longer available."
        return true
    }
}

/// "From travellers": other members' memories. Your own Visits are listed under Your memories.
struct PublicMemoriesSection: View {
    let model: PublicMemoriesModel
    let onOpenAuthor: (UUID) -> Void
    let onOpenPhotos: (UUID?) -> Void
    let onReport: (ReportTarget) -> Void
    /// Friends' entries, already shown in their own section above.
    var excludedIDs: Set<UUID> = []

    private var others: [PublicMemory] { model.memories.filter { !$0.isOwn && !excludedIDs.contains($0.id) } }

    private var header: some View {
        Text("From everyone else").font(.roamTitle(.title3)).accessibilityAddTraits(.isHeader)
    }

    @ViewBuilder private var allPhotos: some View {
        if model.memories.contains(where: { !$0.media.isEmpty }) {
            Button("All photos") { onOpenPhotos(nil) }
                .font(.subheadline.weight(.semibold))
                .lineLimit(1)
                .fixedSize()
                .frame(minHeight: Theme.minimumHitTarget)
                .tapID("detail-all-photos")
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.m) {
            ViewThatFits(in: .horizontal) {
                HStack { header; Spacer(minLength: 0); allPhotos }
                VStack(alignment: .leading, spacing: Theme.Spacing.s) { header; allPhotos }
            }
            if let error = model.error {
                InlineRetryView(message: model.hasLoaded ? "Couldn't refresh memories. \(error)" : error) { Task { await model.load() } }
                    .accessibilityIdentifier("memories-error")
            }
            if !model.hasLoaded && model.isLoading {
                SkeletonList(rows: 2)
            } else if model.hasLoaded && others.isEmpty {
                Text("Nobody else has shared anything about this place yet.")
                    .font(.subheadline).foregroundStyle(Theme.secondaryText)
                    .accessibilityIdentifier("memories-empty")
            } else {
                ForEach(others) { memory in
                    PublicMemoryCard(memory: memory, onOpenAuthor: { onOpenAuthor(memory.author.id) },
                                     onOpenPhotos: { _ in onOpenPhotos(memory.id) }, onReport: { onReport(.visit(memory.id)) })
                    Divider()
                }
                if let pageError = model.pageError {
                    InlineRetryView(message: pageError, retryTitle: "Load more") { Task { await model.loadMore() } }
                } else if model.nextCursor != nil {
                    Button(model.loadingMore ? "Loading…" : "Show more memories") { Task { await model.loadMore() } }
                        .disabled(model.loadingMore)
                        .frame(minHeight: Theme.minimumHitTarget)
                        .tapID("memories-more")
                }
            }
        }
        .roamCard()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("detail-public-memories")
    }
}

/// Friends who've been here, as a card with no title: one row each, their name with when they last went tucked right
/// under it, and their stars at the far right when they ranked it.
struct FriendMemoriesSection: View {
    /// Your own row at the top, when you've ranked the place.
    struct Yours {
        let member: MemberSummary
        let score: Score
        let lastVisit: VisitDate?
    }

    let memories: [PublicMemory]
    var yours: Yours? = nil
    let onOpenVisits: (MemberSummary) -> Void
    let onReport: (ReportTarget) -> Void

    /// Each friend once, with their latest visit.
    private var latest: [PublicMemory] {
        let byFriend = Dictionary(grouping: memories) { $0.author.id }
        return byFriend.values.compactMap { $0.sorted(by: Self.newer).first }.sorted(by: Self.newer)
    }

    private static func newer(_ a: PublicMemory, _ b: PublicMemory) -> Bool {
        switch (a.visitDate.date, b.visitDate.date) {
        case let (x?, y?) where x != y: return x > y
        case (nil, _?): return false
        case (_?, nil): return true
        default: return a.createdAt > b.createdAt
        }
    }

    var body: some View {
        if memories.isEmpty && yours == nil {
            Label("None of your friends have been here yet.", systemImage: "person.2")
                .font(.footnote).foregroundStyle(Theme.secondaryText)
                .accessibilityIdentifier("friend-memories-empty")
        } else {
            let rows = latest
            VStack(spacing: 0) {
                if let yours {
                    ownRow(yours)
                    if !rows.isEmpty { RowSeparator() }
                }
                ForEach(rows) { memory in
                    row(memory)
                    if memory.id != rows.last?.id { RowSeparator() }
                }
            }
            .roamCard(padding: Theme.Spacing.m)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("detail-friend-memories")
        }
    }

    private func stars(_ value: String) -> some View {
        Label(value, systemImage: "star.fill")
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(Roam.ink)
            .labelStyle(.titleAndIcon)
    }

    /// You, laid out like a friend: your stars from your ranking.
    private func ownRow(_ yours: Yours) -> some View {
        line(member: yours.member, name: "You", date: yours.lastVisit, score: yours.score)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("detail-own-review")
    }

    private func line(member: MemberSummary, name: String, date: VisitDate?, score: Score?, opensVisits: Bool = false) -> some View {
        HStack(spacing: Theme.Spacing.m) {
            AvatarView(member: member, size: 48)
            VStack(alignment: .leading, spacing: -2) {
                Text(name).font(.headline).foregroundStyle(Roam.ink).lineLimit(1)
                Text(date?.date.map { "Visited \($0.displayString)" } ?? "Visit date unknown")
                    .font(.footnote).foregroundStyle(Roam.inkMuted).lineLimit(1)
            }
            Spacer(minLength: 0)
            if let score {
                stars(score.formatted)
                    .accessibilityLabel("Rated \(score.formatted) out of 5")
            }
            if opensVisits {
                Image(systemName: "chevron.right").font(.caption.weight(.semibold))
                    .foregroundStyle(Roam.inkMuted).accessibilityHidden(true)
            }
        }
        .padding(.vertical, Theme.Spacing.s)
        .contentShape(Rectangle())
    }

    private func row(_ memory: PublicMemory) -> some View {
        Button { onOpenVisits(memory.author) } label: {
            VStack(alignment: .leading, spacing: 0) {
                line(member: memory.author, name: memory.author.displayName, date: memory.visitDate,
                     score: memory.score, opensVisits: true)
                if let companions = memory.companions, !companions.isEmpty {
                    Text("With \(companions.map(\.displayName).formatted(.list(type: .and)))")
                        .font(.footnote).foregroundStyle(Roam.inkMuted)
                        .padding(.leading, 48 + Theme.Spacing.m)
                        .padding(.bottom, Theme.Spacing.s)
                }
            }
        }.tapID("publicmemoriessection.with")
        .buttonStyle(.plain)
        .accessibilityHint("Opens visits at this place")
        .contextMenu {
            Button { onReport(.visit(memory.id)) } label: { Label("Report", systemImage: "flag") }
        }
        .accessibilityElement(children: .combine)
        .tapID("memory-card-\(memory.id.uuidString)")
    }
}

struct PublicMemoryCard: View {
    let memory: PublicMemory
    let onOpenAuthor: () -> Void
    let onOpenPhotos: (UUID) -> Void
    let onReport: () -> Void
    var compactNote = true
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.s) {
            HStack(alignment: .top, spacing: Theme.Spacing.m) {
                Button(action: onOpenAuthor) {
                    HStack(spacing: Theme.Spacing.m) {
                        AvatarView(member: memory.author, size: 36)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(memory.author.displayName).font(.subheadline.weight(.semibold))
                            Text(memory.visitDate.date.map { "Visited \($0.displayString)" } ?? "Visit date unknown")
                                .font(.caption).foregroundStyle(Theme.secondaryText)
                        }
                    }
                    .frame(minHeight: Theme.minimumHitTarget, alignment: .leading)
                }.tapID("publicmemoriessection.visited")
                .buttonStyle(.plain)
                .allowsHitTesting(MemberProfiles.available)
                .accessibilityLabel("\(memory.author.displayName), \(memory.visitDate.displayString)")
                .accessibilityHint(MemberProfiles.available ? "Opens the profile" : "")
                Spacer(minLength: 0)
                if Score.isShown, let score = memory.score {
                    Text(score.formatted)
                        .font(.system(.body, design: .rounded).bold())
                        .monospacedDigit()
                        .frame(minHeight: Theme.minimumHitTarget)
                        .accessibilityLabel("Rated \(score.formatted) out of 5")
                }
            }
            if !memory.publicNote.isEmpty {
                Text(memory.publicNote)
                    .font(.body)
                    .lineLimit(compactNote && !expanded ? 4 : nil)
                    .fixedSize(horizontal: false, vertical: true)
                if compactNote && memory.publicNote.count > 180 && !expanded {
                    Button("See more") { expanded = true }.tapID("publicmemoriessection.see-more").font(.footnote.weight(.semibold))
                }
            }
            if !memory.media.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: Theme.Spacing.s) {
                        ForEach(Array(memory.media.sorted { $0.position < $1.position }.enumerated()), id: \.element.id) { index, media in
                            Button { onOpenPhotos(media.id) } label: {
                                RemoteImageView(path: media.path, accessibilityLabel: "Photo \(index + 1) from \(memory.author.displayName)'s visit")
                                    .frame(width: 120, height: 96)
                                    .clipShape(RoundedRectangle(cornerRadius: 10))
                            }
                            .buttonStyle(.plain)
                            .tapID("memory-photo-\(memory.id.uuidString)-\(index)")
                        }
                    }
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("memory-card-\(memory.id.uuidString)")
        .contextMenu { Button("Report", systemImage: "flag", action: onReport) }
    }
}
