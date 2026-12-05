import Foundation

/// Gathers the city, state and country photo lookups made within a moment of each other (Discover's cards each ask as
/// they appear) and sends them as one google-place request instead of one each. A server too old to take several at
/// once is asked one at a time from then on, so the app works whichever is deployed.
actor AreaPhotoBatcher {
    typealias Photo = (url: URL, credit: String?)
    enum Answer: Sendable {
        case photos([Photo?])
        case unsupported
        case failed
    }

    /// How long to wait for more lookups before sending, and the most in one request.
    private let gather: Duration = .milliseconds(40)
    private let limit = 40
    private var waiting: [(body: [String: String], reply: CheckedContinuation<Photo?, Never>)] = []
    private var scheduled = false
    private var batchesWork = true

    func photo(_ body: [String: String], batch: @escaping @Sendable ([[String: String]]) async -> Answer,
               single: @escaping @Sendable ([String: String]) async -> Photo?) async -> Photo? {
        guard batchesWork else { return await single(body) }
        return await withCheckedContinuation { reply in
            waiting.append((body, reply))
            guard !scheduled else { return }
            scheduled = true
            Task { await send(batch: batch, single: single) }
        }
    }

    private func send(batch: @escaping @Sendable ([[String: String]]) async -> Answer,
                      single: @escaping @Sendable ([String: String]) async -> Photo?) async {
        try? await Task.sleep(for: gather)
        let ready = waiting
        waiting = []
        scheduled = false
        for start in stride(from: 0, to: ready.count, by: limit) {
            let group = Array(ready[start..<min(start + limit, ready.count)])
            Task {
                if group.count == 1 {
                    group[0].reply.resume(returning: await single(group[0].body))
                    return
                }
                switch await batch(group.map(\.body)) {
                case .photos(let photos):
                    for (item, photo) in zip(group, photos) { item.reply.resume(returning: photo) }
                case .failed:
                    for item in group { item.reply.resume(returning: nil) }
                case .unsupported:
                    noteUnsupported()
                    await withTaskGroup(of: Void.self) { tasks in
                        for item in group { tasks.addTask { item.reply.resume(returning: await single(item.body)) } }
                    }
                }
            }
        }
    }

    private func noteUnsupported() { batchesWork = false }
}
