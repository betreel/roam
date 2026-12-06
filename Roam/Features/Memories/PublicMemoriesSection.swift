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

    /// A person's row: no chevron (tapping a friend opens their profile).
    private func line(member: MemberSummary, name: String, date: VisitDate?, score: Score?) -> some View {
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
        }
        .padding(.vertical, Theme.Spacing.s)
        .contentShape(Rectangle())
    }

    private func row(_ memory: PublicMemory) -> some View {
        Button { onOpenVisits(memory.author) } label: {
            line(member: memory.author, name: memory.author.displayName, date: memory.visitDate, score: memory.score)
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
