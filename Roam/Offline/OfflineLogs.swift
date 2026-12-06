import Foundation
import Observation

/// A log saved with no connection: everything filled in, waiting on the phone until it can be sent.
struct OfflineLog: Codable, Hashable, Identifiable, Sendable {
    enum Kind: String, Codable, Sendable { case firstLog, addVisit }
    enum State: Codable, Hashable, Sendable {
        /// Kept on the phone; goes when the connection is back.
        case waiting
        /// Sent as an unranked log; the feeling it was saved with is waiting for its comparisons.
        case needsRanking
        /// The server turned it down (the place is gone, say). Kept so it can be read and removed.
        case failed(String)
    }

    /// Also the save's operation ID, so sending twice can't log it twice.
    let id: UUID
    var experience: ExperienceSummary
    var kind: Kind
    var category: ExperienceCategory
    /// The feeling chosen when logging; ranking it needs the server, so it waits for the connection.
    var sentiment: Sentiment?
    /// The visit as filled in, with only photos already on the server in `mediaIDs`.
    var visit: VisitPayload
    /// New photos picked offline, kept in this photo draft until they can upload.
    var photoDraftID: String?
    var createdAt: Date
    var state: State = .waiting
}

/// Logs saved offline. They're sent, unranked, as soon as the connection is back; a log saved with a feeling then
/// asks to be ranked (Profile shows them). One file in the signed-in account's storage, so signing out drops them.
@MainActor
@Observable
final class OfflineLogs {
    private static let fileName = "offline-logs"

    private(set) var logs: [OfflineLog] = []
    /// Goes up each time logs are sent, so screens showing your places can reload.
    private(set) var sentCount = 0
    private var sending = false
    private let services: AppServices

    /// The signed-in account; nil when signed out.
    var userID: UUID? {
        didSet {
            guard userID != oldValue else { return }
            logs = userID.flatMap { services.storage.read([OfflineLog].self, name: Self.fileName, userID: $0) } ?? []
        }
    }

    init(services: AppServices) {
        self.services = services
    }

    var waiting: [OfflineLog] { logs.filter { $0.state == .waiting } }

    func log(for experienceID: UUID) -> OfflineLog? { logs.last { $0.experience.id == experienceID } }

    func add(_ log: OfflineLog) {
        logs.removeAll { $0.id == log.id }
        logs.append(log)
        save()
        Log.action("offline.log_queued", ["kind": log.kind.rawValue, "photos": log.photoDraftID == nil ? "no" : "yes"])
    }

    /// Ranked, or the ranking was turned down: it's off the list.
    func remove(_ id: UUID) {
        guard let log = logs.first(where: { $0.id == id }) else { return }
        logs.removeAll { $0.id == id }
        save()
        if case .failed = log.state, let draft = log.photoDraftID, let userID { services.storage.removePhotoDraft(draftID: draft, userID: userID) }
    }

    /// Sends every waiting log, oldest first. Stops at the first one that gets no answer.
    func sendWaiting() async {
        guard !sending, let userID, !waiting.isEmpty else { return }
        sending = true
        defer { sending = false }
        var sent = 0
        for log in waiting {
            guard self.userID == userID else { return }
            do {
                try await send(log, userID: userID)
                sent += 1
            } catch let error where error.isConnectionProblem {
                break
            } catch {
                update(log.id) { $0.state = .failed(error.roamMessage) }
                Log.error("offline.log_send", error)
            }
        }
        if sent > 0 {
            sentCount += 1
            Log.action("offline.logs_sent", ["count": String(sent)])
        }
    }

    private func send(_ log: OfflineLog, userID: UUID) async throws {
        var visit = log.visit
        var photos: PhotoDraftModel?
        if let draftID = log.photoDraftID {
            let draft = PhotoDraftModel(ownerID: userID, draftID: draftID, storage: services.storage, media: services.media,
                                        currentAccount: { [weak self] in self?.userID })
            for asset in draft.assets where asset.existing == nil && asset.status != .ready {
                await draft.retry(assetID: asset.id)
            }
            // Still no connection for the photos: try again later rather than send without them.
            let unreachable = [RoamError.offline.roamMessage, RoamError.timeout.roamMessage]
            if draft.assets.contains(where: { $0.status == .failed && unreachable.contains($0.error ?? "") }) { throw RoamError.offline }
            visit.mediaIDs = log.visit.mediaIDs + (try draft.attachmentIDs()).filter { !log.visit.mediaIDs.contains($0) }
            photos = draft
        }
        let request = AddVisitRequest(operationID: log.id, experienceID: log.experience.id, visit: visit,
                                      category: log.kind == .firstLog ? log.category : nil)
        _ = try await services.ranking.addVisit(request)
        photos?.committed()
        if log.kind == .firstLog, log.sentiment != nil {
            update(log.id) { $0.state = .needsRanking; $0.photoDraftID = nil }
        } else {
            logs.removeAll { $0.id == log.id }
            save()
        }
    }

    private func update(_ id: UUID, _ change: (inout OfflineLog) -> Void) {
        guard let index = logs.firstIndex(where: { $0.id == id }) else { return }
        change(&logs[index])
        save()
    }

    private func save() {
        guard let userID else { return }
        do { try services.storage.write(logs, name: Self.fileName, userID: userID) } catch { Log.error("offline.logs_save", error) }
    }
}
