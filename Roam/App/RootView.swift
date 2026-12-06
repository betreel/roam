import SwiftUI

struct RootView: View {
    @Environment(AppServices.self) private var services
    @Environment(SessionStore.self) private var session
    @Environment(LibraryStore.self) private var library
    @Environment(AppRouter.self) private var router
    @Environment(DestinationStore.self) private var destinations
    @Environment(ActivityChangeStore.self) private var activityChanges
    @Environment(SettingsStore.self) private var settingsStore
    @Environment(ConnectionMonitor.self) private var connection
    @Environment(OfflineLogs.self) private var offlineLogs
    @Environment(\.scenePhase) private var scenePhase
    @State private var offlinePack: OfflinePack?

    var body: some View {
        Group {
            #if ROAM_FIXTURES
            if services.options.showComponentCatalog {
                ComponentCatalogView()
            } else {
                content
            }
            #else
            content
            #endif
        }
        // Logs every tap for the beta's event trail.
        .background(TapRecorderInstaller().allowsHitTesting(false))
        .environment(\.roamDistanceUnit, settingsStore.applied.distanceUnit)
        .environment(\.roamHapticsEnabled, settingsStore.applied.hapticsEnabled)
        .task { await session.bootstrap() }
        // Keeps reachable places on the phone for offline: a little after signing in (so it never slows the first
        // screens), when the app comes back, and when the connection returns.
        .task(id: session.userID) {
            services.offline.userID = session.userID
            // Map pictures saved by an earlier build (no longer used: offline pages open full screen without a map).
            if let userID = session.userID {
                let folder = services.storage.directory(for: userID)
                Task.detached(priority: .utility) {
                    for name in ["offline-maps", "offline-map-pictures", "offline-map-pictures-2", "offline-map-pictures-3", "offline-map-pictures-4", "offline-map-pictures-colour-preview"] {
                        try? FileManager.default.removeItem(at: folder.appendingPathComponent(name, isDirectory: true))
                    }
                }
            }
            offlineLogs.userID = session.userID
            library.userID = session.userID
            library.isOffline = { [connection] in !connection.isOnline }
            guard session.userID != nil else { return }
            // Logs and saves made offline go first: they're yours, and small.
            await offlineLogs.sendWaiting()
            await library.sendQueued()
            await OfflineBugReports.shared.sendSaved(using: services.bugReports)
            try? await Task.sleep(for: .seconds(8))
            await refreshOfflinePack()
        }
        .onChange(of: connection.reconnects) {
            Task { await offlineLogs.sendWaiting(); await library.sendQueued(); await OfflineBugReports.shared.sendSaved(using: services.bugReports); await refreshOfflinePack() }
        }
        // Coming back from the background only: at launch the task above waits, so it never slows the first screens.
        .onChange(of: scenePhase) { old, phase in
            if phase == .active, old == .background {
                Task { await offlineLogs.sendWaiting(); await library.sendQueued(); await OfflineBugReports.shared.sendSaved(using: services.bugReports); await refreshOfflinePack() }
            }
        }
        // Logs sent from the phone: your places and the feed pick them up.
        .onChange(of: offlineLogs.sentCount) {
            library.noteChanged()
            activityChanges.markFeedStale()
            Task { await library.refresh() }
        }
        .onChange(of: session.userID) { _, _ in
            library.reset()
            destinations.reset()
            activityChanges.reset()
            settingsStore.reset()
            router.reset(initialTab: services.options.initialTab ?? .forYou)
        }
    }

    private func refreshOfflinePack() async {
        let pack = offlinePack ?? OfflinePack(services: services)
        offlinePack = pack
        await pack.refreshIfDue(connection: connection)
    }

    @ViewBuilder private var content: some View {
        if session.isRecoveringPassword && session.userID != nil {
            SetNewPasswordView()
        } else {
            switch session.phase {
            case .launching:
                LaunchView()
            case .notConfigured:
                ConfigurationMissingView()
            case .restoreFailed(let message):
                RestoreFailedView(message: message)
            case .signedOut:
                WelcomeFlowView()
            case .needsProfile(let auth):
                ProfileSetupFlowView(auth: auth)
                    .id(auth.userID)
            case .ready:
                // The loading screen stays over the app while Discover gets its suggestions and first photos, so it's
                // ready when the loading screen goes.
                ZStack {
                    MainTabView()
                        .id(session.userID)
                        .accessibilityHidden(services.launchOrder.curtainUp)
                        .onAppear { services.launchOrder.appOpened(onDiscover: router.selectedTab == .forYou) }
                    if services.launchOrder.curtainUp {
                        LaunchView().transition(.opacity)
                    }
                }
                .animation(.easeOut(duration: 0.25), value: services.launchOrder.curtainUp)
                .task(id: session.userID) {
                    let owner = session.userID
                    if let owner { Task { await settingsStore.load(userID: owner) } }
                    await library.refresh()
                    guard owner == session.userID else { return }
                    if let userID = session.userID {
                        destinations.load(userID: userID, home: session.profile?.homeCity)
                    }
                    if session.consumeJustCompletedSetup() {
                        router.reset(initialTab: .myPlaces)
                        services.launchOrder.liftCurtain(because: "after_setup")
                    }
                    if let retained = session.pendingRouteAfterReauth {
                        session.pendingRouteAfterReauth = nil
                        router.push(retained)
                    }
                    #if ROAM_FIXTURES
                    if services.options.initialRoute == "globe", let userID = session.userID {
                        router.push(.globe(userID))
                    }
                    switch services.options.initialRoute {
                    case "search": router.selectedTab = .forYou
                    case "explore": router.openExplore()
                    case "profile": router.selectedTab = .myPlaces
                    case "settings": router.push(.settings)
                    case "help-support": router.push(.settings); router.push(.help(.support))
                    case "help-privacy": router.push(.settings); router.push(.help(.privacy))
                    default: break
                    }
                    #endif
                }
            }
        }
    }
}

/// While Roam opens: just the name, as on the welcome screen, and a spinner.
struct LaunchView: View {
    @ScaledMetric(relativeTo: .largeTitle) private var wordmarkSize: CGFloat = 72

    var body: some View {
        VStack(spacing: Theme.Spacing.l) {
            Text("Roam")
                .font(.system(size: wordmarkSize, weight: .bold, design: .rounded))
                .foregroundStyle(Roam.ink)
            ProgressView()
                .accessibilityLabel("Opening Roam")
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Roam.paper)
        .screenIdentifier("launch-view")
    }
}

struct RestoreFailedView: View {
    let message: String
    @Environment(SessionStore.self) private var session

    var body: some View {
        EmptyStateView(systemImage: "wifi.exclamationmark", title: "Couldn't open Roam", message: message,
                       primaryTitle: "Try again", primaryAction: { Task { await session.bootstrap() } },
                       secondaryTitle: "Sign in again", secondaryAction: { Task { await session.signOut() } })
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Theme.groupedCanvas)
    }
}

struct ConfigurationMissingView: View {
    var body: some View {
        EmptyStateView(systemImage: "gearshape.2", title: "Roam isn't configured",
                       message: "This build has no backend URL or publishable key. Run scripts/configure-local.sh, then rebuild.")
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Theme.groupedCanvas)
    }
}
