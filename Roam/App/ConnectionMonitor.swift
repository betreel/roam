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
    /// Goes up when someone tries to move something that can't work offline (the saved map), so the offline circle
    /// can draw the eye to why.
    private(set) var nudges = 0
    func nudge() { if !isOnline { nudges += 1 } }
    /// On mobile data or a personal hotspot: big downloads wait for Wi-Fi.
    private(set) var isExpensive = false

    @ObservationIgnored private let monitor = NWPathMonitor()
    @ObservationIgnored private var offlineSince: Date?

    init(forcedOffline: Bool = false) {
        if forcedOffline {
            isOnline = false
            return
        }
        monitor.pathUpdateHandler = { [weak self] path in
            let online = path.status == .satisfied
            let expensive = path.isExpensive
            Task { @MainActor in
                self?.isExpensive = expensive
                self?.update(online: online)
            }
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

extension Error {
    /// No answer because the connection is down or too slow, rather than a real answer from the server.
    var isConnectionProblem: Bool {
        if self is URLError { return true }
        switch self as? RoamError {
        case .offline, .timeout: return true
        default: return false
        }
    }
}
