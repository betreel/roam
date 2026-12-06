import Foundation
import Network
import Observation

/// Whether the phone can reach the internet, from the system's network path. Screens read `isOnline` to show the
/// offline banner, and watch `reconnects` to reload what failed while the connection was down.
@MainActor @Observable
final class ConnectionMonitor {
    /// True until the system says otherwise, so the app never flashes "offline" while it starts.
    private(set) var isOnline = true
    /// Goes up by one each time the connection comes back after being down.
    private(set) var reconnects = 0

    @ObservationIgnored private let monitor = NWPathMonitor()
    @ObservationIgnored private var offlineSince: Date?

    init(forcedOffline: Bool = false) {
        if forcedOffline {
            isOnline = false
            return
        }
        monitor.pathUpdateHandler = { [weak self] path in
            let online = path.status == .satisfied
            Task { @MainActor in self?.update(online: online) }
        }
        monitor.start(queue: DispatchQueue(label: "roam.connection", qos: .utility))
    }

    private func update(online: Bool) {
        guard online != isOnline else { return }
        isOnline = online
        if online {
            reconnects += 1
            let seconds = offlineSince.map { Int(Date.now.timeIntervalSince($0)) } ?? 0
            offlineSince = nil
            Log.action("connection.online", ["offline_seconds": String(seconds)])
        } else {
            offlineSince = .now
            Log.action("connection.offline")
        }
    }
}
