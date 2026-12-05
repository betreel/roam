import Foundation
import Observation

/// The viewer's bookmarks and rated experiences, shared by every surface so Save/Log state stays
/// synchronized. Bookmarks update optimistically and roll back on failure.
@MainActor
@Observable
final class LibraryStore {
    private(set) var library: UserLibrary = .empty
    private(set) var pending: [UUID: Bool] = [:]
    private(set) var lastError: String?
    /// Bumped after any acknowledged write so open screens can refresh derived data.
    private(set) var revision = 0

    private let lists: any ListService
    private var accountGeneration = 0
    /// Whether a snapshot has loaded since sign-in.
    private var hasSnapshot = false

    init(services: AppServices) {
        self.lists = services.lists
    }

    init(lists: any ListService) { self.lists = lists }

    func refresh() async {
        let span = Log.span("load.my_places"); defer { span.end() }
        let generation = accountGeneration
        let requestedRevision = revision
        if let latest = try? await lists.library(), generation == accountGeneration, requestedRevision == revision {
            // A snapshot begun before an acknowledged write must not undo that write locally.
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
        pending[experienceID] = saved
        lastError = nil
        do {
            let persisted = try await lists.setBookmark(experienceID: experienceID, saved: saved)
            guard generation == accountGeneration else { return false }
            if persisted { library.bookmarked.insert(experienceID) } else { library.bookmarked.remove(experienceID) }
            pending[experienceID] = nil
            revision += 1
            return true
        } catch {
            guard generation == accountGeneration else { return false }
            if previous { library.bookmarked.insert(experienceID) } else { library.bookmarked.remove(experienceID) }
            pending[experienceID] = nil
            lastError = error.roamMessage
            if case RoamError.alreadyRated = error { await refresh() }
            return false
        }
    }

    func applyRated(_ experienceID: UUID, category: ExperienceCategory) {
        library.rated[experienceID] = category
        library.bookmarked.remove(experienceID)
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
