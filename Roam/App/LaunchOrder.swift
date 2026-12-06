import Foundation
import Observation
import SwiftUI

/// Discover loads first when the app opens: the Friends and Profile tabs hold their first load until Discover's
/// suggestions are in (or a few seconds pass), so on a slow connection Discover isn't sharing it with screens nobody is
/// looking at yet. A tab that's opened loads straight away.
///
/// It also keeps the Roam loading screen up over Discover until Discover is ready to look at: its suggestions are in and
/// the photos on its first screen have loaded (photos already on the phone show at once), for at most a few seconds.
@MainActor
@Observable
final class LaunchOrder {
    /// When the app process started (set first thing in `RoamApp.init`).
    nonisolated(unsafe) static var appStarted: ContinuousClock.Instant = .now
    @ObservationIgnored private var shownLogged = false

    /// The loading screen is still up over the app.
    private(set) var curtainUp = true
    /// Photos on Discover's first screen that haven't shown yet.
    @ObservationIgnored private var loadingPhotos = Set<UUID>()
    @ObservationIgnored private var photosWaitedFor = Set<UUID>()
    @ObservationIgnored private var curtainClockStarted = false
    /// The longest the loading screen stays once the app is open behind it, so a slow connection never leaves you on it.
    private let longestCurtain: Duration = .seconds(3)

    /// Logs how long after the app started Discover first showed suggestions (`launch.discover_shown`), once per launch,
    /// and whether they were last time's (saved) or fresh from the server: the launch time people actually see.
    func discoverShown(from source: String) {
        guard !shownLogged else { return }
        shownLogged = true
        Log.timing("launch.discover_shown", ms: Self.appStarted.elapsedMilliseconds, ["from": source])
    }

    @ObservationIgnored private var discoverDone = false
    @ObservationIgnored private var waiting: [CheckedContinuation<Void, Never>] = []
    /// The longest another tab waits, in case Discover never finishes (offline, say).
    private let longestWait: Duration = .seconds(3)

    func discoverLoaded() {
        guard !discoverDone else { return }
        discoverDone = true
        let ready = waiting
        waiting = []
        ready.forEach { $0.resume() }
        liftCurtainIfReady()
    }

    // MARK: The loading screen

    /// The app is open behind the loading screen: from now it stays at most `longestCurtain`. Opening on another tab than
    /// Discover lifts it straight away.
    func appOpened(onDiscover: Bool) {
        guard curtainUp, !curtainClockStarted else { return }
        curtainClockStarted = true
        guard onDiscover else { liftCurtain(because: "other_tab"); return }
        Task { [longestCurtain] in
            try? await Task.sleep(for: longestCurtain)
            self.liftCurtain(because: "time_limit")
        }
    }

    /// A photo on Discover's first screen is still loading (or still being looked up).
    func photoLoading(_ id: UUID) {
        guard curtainUp else { return }
        loadingPhotos.insert(id)
        photosWaitedFor.insert(id)
    }

    /// That photo has shown, failed, or gone off screen.
    func photoDone(_ id: UUID) {
        guard loadingPhotos.remove(id) != nil else { return }
        liftCurtainIfReady()
    }

    /// Lifts it now, for screens that aren't Discover (My Places after setup).
    func liftCurtain(because reason: String) {
        guard curtainUp else { return }
        curtainUp = false
        loadingPhotos = []
        Log.timing("launch.curtain_lifted", ms: Self.appStarted.elapsedMilliseconds,
                   ["reason": reason, "photos": "\(photosWaitedFor.count)"])
    }

    private func liftCurtainIfReady() {
        guard curtainUp, discoverDone, loadingPhotos.isEmpty else { return }
        // A moment for cards that just appeared to say their photo is loading, so it doesn't lift between two cards.
        Task {
            try? await Task.sleep(for: .milliseconds(250))
            if self.discoverDone && self.loadingPhotos.isEmpty { self.liftCurtain(because: "ready") }
        }
    }

    /// Returns once Discover has loaded, or after the longest wait.
    func afterDiscover() async {
        guard !discoverDone else { return }
        let span = Log.span("launch.waited_for_discover")
        Task { [longestWait] in
            try? await Task.sleep(for: longestWait)
            self.discoverLoaded()
        }
        await withCheckedContinuation { waiting.append($0) }
        span.end()
    }

    // MARK: The Friends tab

    @ObservationIgnored private var friendsDone = false
    @ObservationIgnored private var waitingForFriends: [CheckedContinuation<Void, Never>] = []

    /// The Friends tab's first load is in (or failed). The Profile tab is built after it, so the two aren't built in the
    /// same frame.
    func friendsLoaded() {
        guard !friendsDone else { return }
        friendsDone = true
        let ready = waitingForFriends
        waitingForFriends = []
        ready.forEach { $0.resume() }
    }

    /// Returns once the Friends tab has loaded, or after the longest wait.
    func afterFriends() async {
        guard !friendsDone else { return }
        Task { [longestWait] in
            try? await Task.sleep(for: longestWait)
            self.friendsLoaded()
        }
        await withCheckedContinuation { waitingForFriends.append($0) }
    }

    /// A new account starts again with Discover first, behind the loading screen.
    func reset() {
        friendsDone = false
        discoverDone = false
        curtainUp = true
        curtainClockStarted = false
        loadingPhotos = []
        photosWaitedFor = []
    }
}

extension EnvironmentValues {
    /// Set on Discover while the loading screen is up: its photos say when they've loaded, so it lifts once they have.
    @Entry var launchCurtain: LaunchOrder? = nil
}
