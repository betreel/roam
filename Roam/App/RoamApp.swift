import SwiftUI
import UIKit

@main
struct RoamApp: App {
    @State private var services: AppServices
    @State private var session: SessionStore
    @State private var library: LibraryStore
    @State private var router: AppRouter
    @State private var destinations: DestinationStore
    @State private var activityChanges = ActivityChangeStore()
    @State private var settingsStore: SettingsStore
    @State private var connection: ConnectionMonitor
    @State private var offlineLogs: OfflineLogs
    @Environment(\.scenePhase) private var scenePhase

    init() {
        // The moment the app started, for "how long until Discover showed something" (launch.discover_shown).
        LaunchOrder.appStarted = .now
        // Downloaded photos are kept on the phone (memory, then the app's Caches folder) for as long as their servers
        // allow, so a photo seen before shows straight away, even after the app restarts.
        URLCache.shared = URLCache(memoryCapacity: 64 * 1024 * 1024, diskCapacity: 512 * 1024 * 1024)
        // The country and region outlines are read in the background now, ready for the first globe.
        CountryGeometry.preload()
        let services = AppServices.make()
        Telemetry.shared.start(transport: services.telemetry)
        _services = State(initialValue: services)
        _session = State(initialValue: SessionStore(services: services))
        _library = State(initialValue: LibraryStore(services: services))
        _router = State(initialValue: AppRouter(initialTab: services.options.initialTab ?? .forYou))
        _destinations = State(initialValue: DestinationStore(storage: services.storage))
        _settingsStore = State(initialValue: SettingsStore(service: services.settings, storage: services.storage))
        _connection = State(initialValue: ConnectionMonitor(forcedOffline: services.options.forceOffline))
        _offlineLogs = State(initialValue: OfflineLogs(services: services))
        let largeTitle = UIFont.preferredFont(forTextStyle: .largeTitle)
        if let rounded = largeTitle.fontDescriptor.withSymbolicTraits(.traitBold)?.withDesign(.rounded) {
            UINavigationBar.appearance().largeTitleTextAttributes = [.font: UIFont(descriptor: rounded, size: 0)]
        }
        if services.options.uiTesting {
            UIView.setAnimationsEnabled(false)
        }
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                // Scrolling any list or page puts the keyboard away, as in Apple's own apps.
                .scrollDismissesKeyboard(.immediately)
                .environment(services)
                .environment(session)
                .environment(library)
                .environment(router)
                .environment(destinations)
                .environment(activityChanges)
                .environment(settingsStore)
                .environment(services.images)
                .environment(connection)
                .environment(offlineLogs)
                .tint(Roam.ink)
                .background(Roam.paper)
                .onChange(of: scenePhase) { _, phase in
                    switch phase {
                    case .active: Telemetry.shared.didBecomeActive()
                    case .background: Telemetry.shared.didEnterBackground()
                    default: break
                    }
                }
                .onOpenURL { url in
                    Task { await handleOpenURL(url) }
                }
        }
    }

    /// Only `roam://auth-callback` is handled; external content deep links are deferred.
    @MainActor
    private func handleOpenURL(_ url: URL) async {
        guard url.scheme == "roam", url.host == "auth-callback" else { return }
        do {
            switch try await services.auth.handleCallback(url) {
            case .signedIn(let auth):
                await session.didAuthenticate(auth)
            case .passwordRecovery(let auth):
                session.isRecoveringPassword = true
                await session.didAuthenticate(auth)
            }
        } catch {
            session.callbackError = error.roamMessage
        }
    }
}
