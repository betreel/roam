import Foundation

/// Discover loads first when the app opens: the Friends and Profile tabs hold their first load until Discover's
/// suggestions are in (or a few seconds pass), so on a slow connection Discover isn't sharing it with screens nobody is
/// looking at yet. A tab that's opened loads straight away.
@MainActor
final class LaunchOrder {
    /// When the app process started (set first thing in `RoamApp.init`).
    nonisolated(unsafe) static var appStarted: ContinuousClock.Instant = .now
    private var shownLogged = false

    /// Logs how long after the app started Discover first showed suggestions (`launch.discover_shown`), once per launch,
    /// and whether they were last time's (saved) or fresh from the server: the launch time people actually see.
    func discoverShown(from source: String) {
        guard !shownLogged else { return }
        shownLogged = true
        Log.timing("launch.discover_shown", ms: Self.appStarted.elapsedMilliseconds, ["from": source])
    }

    private var discoverDone = false
    private var waiting: [CheckedContinuation<Void, Never>] = []
    /// The longest another tab waits, in case Discover never finishes (offline, say).
    private let longestWait: Duration = .seconds(3)

    func discoverLoaded() {
        guard !discoverDone else { return }
        discoverDone = true
        let ready = waiting
        waiting = []
        ready.forEach { $0.resume() }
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

    /// A new account starts again with Discover first.
    func reset() {
        discoverDone = false
    }
}
