import Foundation

/// Bug reports written with no connection: kept on the phone, one folder each (the report, then its screenshots and
/// recordings as files), and sent when the connection is back.
final class OfflineBugReports: @unchecked Sendable {
    static let shared = OfflineBugReports()

    private struct Saved: Codable {
        struct File: Codable {
            var kind: String
            var name: String
            var contentType: String
            var fileExtension: String
        }
        var description: String
        var screen: String?
        var sessionID: UUID
        var lastSeq: Int
        var device: TelemetrySession
        var files: [File]
        var createdAt: Date
    }

    private let lock = NSLock()
    private var sending = false
    private let folder: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("BugReportQueue", isDirectory: true)
    }()

    var count: Int { (try? FileManager.default.contentsOfDirectory(atPath: folder.path).count) ?? 0 }

    func save(_ draft: BugReportDraft) throws {
        let directory = folder.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var files: [Saved.File] = []
        for (index, attachment) in draft.attachments.enumerated() {
            let name = "\(index).\(attachment.fileExtension)"
            try attachment.data.write(to: directory.appendingPathComponent(name), options: [.atomic, .completeFileProtection])
            files.append(.init(kind: attachment.kind.rawValue, name: name, contentType: attachment.contentType,
                               fileExtension: attachment.fileExtension))
        }
        let saved = Saved(description: draft.description, screen: draft.screen, sessionID: draft.sessionID,
                          lastSeq: draft.lastSeq, device: draft.device, files: files, createdAt: .now)
        // The report file goes last, so a half-written folder is never sent.
        try JSONEncoder().encode(saved).write(to: directory.appendingPathComponent("report.json"), options: [.atomic, .completeFileProtection])
        Log.action("bug_report.saved_offline", ["attachments": "\(files.count)"])
    }

    /// Sends every saved report, oldest first; stops at the first that gets no answer.
    func sendSaved(using service: any BugReportService) async {
        guard lock.withLock({ () -> Bool in if sending { return false }; sending = true; return true }) else { return }
        defer { lock.withLock { sending = false } }
        let directories = ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [])
        let reports = directories.compactMap { directory -> (URL, Saved)? in
            guard let data = try? Data(contentsOf: directory.appendingPathComponent("report.json")),
                  let saved = try? JSONDecoder().decode(Saved.self, from: data) else { return nil }
            return (directory, saved)
        }.sorted { $0.1.createdAt < $1.1.createdAt }
        var sent = 0
        for (directory, saved) in reports {
            let attachments = saved.files.compactMap { file -> BugReportDraft.Attachment? in
                guard let kind = BugReportDraft.Attachment.Kind(rawValue: file.kind),
                      let data = try? Data(contentsOf: directory.appendingPathComponent(file.name)) else { return nil }
                return .init(kind: kind, data: data, contentType: file.contentType, fileExtension: file.fileExtension)
            }
            let draft = BugReportDraft(description: saved.description, screen: saved.screen, attachments: attachments,
                                       sessionID: saved.sessionID, lastSeq: saved.lastSeq, device: saved.device)
            do {
                _ = try await service.submitBugReport(draft)
                try? FileManager.default.removeItem(at: directory)
                sent += 1
            } catch let error where error.isConnectionProblem {
                break
            } catch {
                // Turned down (reports off, or signed out): kept, to try again next time.
                Log.error("bug_report.send_saved", error)
                break
            }
        }
        if sent > 0 { Log.action("bug_report.sent_saved", ["count": "\(sent)"]) }
    }
}
