import Foundation
import Observation

/// The viewer's bookmarks and rated experiences, shared by every surface so Save/Log state stays
/// synchronized. Bookmarks update optimistically and roll back on failure, except with no connection: then the change
/// stays and waits on the phone (latest wins per place), and goes when the connection is back (`sendQueued`).
@MainActor
@Observable
final class LibraryStore {
    private(set) var library: UserLibrary = .empty
    private(set) var pending: [UUID: Bool] = [:]
    private(set) var lastError: String?
    /// Bumped after any acknowledged write so open screens can refresh derived data.
    private(set) var revision = 0

    /// Save/unsave taps made offline, waiting to be sent: place → saved. Kept in account storage.
    private(set) var queued: [UUID: Bool] = [:]
    /// The signed-in account, for keeping `queued` on the phone; nil when signed out.
    var userID: UUID? {
        didSet {
            guard userID != oldValue else { return }
            queued = userID.flatMap { storage?.read([UUID: Bool].self, name: Self.queueName, userID: $0) } ?? [:]
            applyQueued()
        }
    }
    /// Whether the connection is down right now (the app's `ConnectionMonitor`).
    var isOffline: () -> Bool = { false }

    private static let queueName = "offline-bookmarks"
    private let lists: any ListService
    private let storage: AccountStorage?
    private var sendingQueued = false
    private var accountGeneration = 0
    /// Whether a snapshot has loaded since sign-in.
    private var hasSnapshot = false

    init(services: AppServices) {
        self.lists = services.lists
        self.storage = services.storage
    }

    init(lists: any ListService) {
        self.lists = lists
        self.storage = nil
    }

    func refresh() async {
        let span = Log.span("load.my_places"); defer { span.end() }
        let generation = accountGeneration
        let requestedRevision = revision
        if let latest = try? await lists.library(), generation == accountGeneration, requestedRevision == revision {
            // A snapshot begun before an acknowledged write must not undo that write locally.
            var latest = latest
            // Saves made offline that haven't gone yet stay on top of what the server knows.
            for (id, saved) in queued where latest.rated[id] == nil {
                if saved { latest.bookmarked.insert(id) } else { latest.bookmarked.remove(id) }
            }
            let changed = latest != library
            library = latest
            // The first snapshot after sign-in isn't news: open screens are loading their own data at the same moment,
            // and bumping here made them all load a second time at launch. Later snapshots that differ still refresh them.
            if hasSnapshot, changed { revision += 1 }
            hasSnapshot = true
        }
    }

    func reset() {
        // Signing in at launch resets a store that's already empty; telling open screens it changed made them load early,
        // ahead of Discover. Only clearing something real (signing out, another account) is news.
        let hadSomething = hasSnapshot || library != .empty || !pending.isEmpty
        accountGeneration += 1
        hasSnapshot = false
        lastError = nil
        library = .empty
        pending = [:]
        // `queued` follows `userID` (another account's are never shown), so it survives a reset for the same account.
        if hadSomething { revision += 1 }
    }

    func isBookmarked(_ id: UUID) -> Bool { pending[id] ?? library.bookmarked.contains(id) }

    func ratedCategory(_ id: UUID) -> ExperienceCategory? { library.rated[id] }

    func saveState(for id: UUID) -> SaveActionState {
        if library.rated[id] != nil { return .alreadyBeen }
        if let target = pending[id] { return .pending(target: target) }
        return library.bookmarked.contains(id) ? .saved : .notSaved
    }

    /// Desired-state bookmark write with optimistic update and rollback. Duplicate taps while a
    /// write is in flight are ignored.
    @discardableResult
    func setBookmark(_ experienceID: UUID, saved: Bool) async -> Bool {
        guard pending[experienceID] == nil else { return false }
        let generation = accountGeneration
        let previous = library.bookmarked.contains(experienceID)
        lastError = nil
        if isOffline() { queue(experienceID, saved: saved); return true }
        pending[experienceID] = saved
        do {
            let persisted = try await lists.setBookmark(experienceID: experienceID, saved: saved)
            guard generation == accountGeneration else { return false }
            if persisted { library.bookmarked.insert(experienceID) } else { library.bookmarked.remove(experienceID) }
            pending[experienceID] = nil
            revision += 1
            return true
        } catch {
            guard generation == accountGeneration else { return false }
            pending[experienceID] = nil
            // No answer because the connection's down: keep the change and send it later.
            if error.isConnectionProblem { queue(experienceID, saved: saved); return true }
            if previous { library.bookmarked.insert(experienceID) } else { library.bookmarked.remove(experienceID) }
            lastError = error.roamMessage
            if case RoamError.alreadyRated = error { await refresh() }
            return false
        }
    }

    /// Shows the change now and keeps it to send when the connection is back.
    private func queue(_ experienceID: UUID, saved: Bool) {
        queued[experienceID] = saved
        if saved { library.bookmarked.insert(experienceID) } else { library.bookmarked.remove(experienceID) }
        revision += 1
        saveQueue()
        Log.action("offline.bookmark_queued", ["saved": saved ? "yes" : "no"])
    }

    private func applyQueued() {
        guard !queued.isEmpty else { return }
        for (id, saved) in queued where library.rated[id] == nil {
            if saved { library.bookmarked.insert(id) } else { library.bookmarked.remove(id) }
        }
        revision += 1
    }

    private func saveQueue() {
        guard let userID, let storage else { return }
        if queued.isEmpty { storage.remove(name: Self.queueName, userID: userID) }
        else { try? storage.write(queued, name: Self.queueName, userID: userID) }
    }

    /// Sends the saves made offline. Stops at the first one that gets no answer; one the server turns down (you've
    /// been there since, say) is dropped and the library refreshed.
    func sendQueued() async {
        guard !sendingQueued, !queued.isEmpty, !isOffline() else { return }
        sendingQueued = true
        defer { sendingQueued = false }
        // Checked against the account rather than `accountGeneration`, which signing in at launch bumps mid-send.
        let account = userID
        var sent = 0, dropped = false
        for (id, saved) in queued {
            guard userID == account else { return }
            do {
                _ = try await lists.setBookmark(experienceID: id, saved: saved)
                sent += 1
            } catch where error.isConnectionProblem {
                break
            } catch {
                dropped = true
                Log.error("offline.bookmark_send", error)
            }
            guard userID == account else { return }
            queued[id] = nil
        }
        saveQueue()
        if sent > 0 { Log.action("offline.bookmarks_sent", ["count": String(sent)]) }
        if sent > 0 || dropped { revision += 1 }
        if dropped { await refresh() }
    }

    func applyRated(_ experienceID: UUID, category: ExperienceCategory) {
        library.rated[experienceID] = category
        library.bookmarked.remove(experienceID)
        if queued.removeValue(forKey: experienceID) != nil { saveQueue() }
        library.visited.insert(experienceID)
        revision += 1
    }

    func applyRatingRemoved(_ experienceID: UUID) {
        library.rated[experienceID] = nil
        revision += 1
    }

    func noteChanged() { revision += 1 }

    func clearError() { lastError = nil }
}
