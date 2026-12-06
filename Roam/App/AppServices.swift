import Foundation
import Observation

/// Dependency container injected into SwiftUI. Debug launch options can select the fixture
/// backend; Release builds always use the real backend and MapKit.
@MainActor
@Observable
final class AppServices {
    let options: LaunchOptions
    let isFixture: Bool
    let isConfigured: Bool
    let auth: any AuthService
    let profiles: any ProfileService
    let places: any PlaceSearchProviding
    let experiences: any ExperienceService
    let lists: any ListService
    let ranking: any RankingService
    let memories: any MemoryService
    let media: any MediaService
    let social: any SocialService
    let feed: any FeedService
    let notifications: any NotificationService
    let settings: any SettingsService
    let travel: any TravelService
    let account: any AccountService
    let plans: any PlanService
    let storage: AccountStorage
    let location: LocationService
    let images: ImageStore
    /// Place pages kept on the phone for offline.
    let offline: OfflinePlaces
    /// Light and dark map pictures of saved places, for offline.
    let offlineMaps: OfflineMaps
    /// Discover first at launch, the other tabs after it.
    let launchOrder = LaunchOrder()
    /// Where bug reports go (the backend, or nowhere in fixtures).
    let bugReports: any BugReportService
    /// Where the event trail goes; nil means it isn't recorded (fixtures, UI tests).
    let telemetry: (any TelemetryTransport)?
    private let healthCheck: (@Sendable () async -> Bool)?

    init<Backend>(options: LaunchOptions, isFixture: Bool, isConfigured: Bool, backend: Backend, places: any PlaceSearchProviding,
                  storage: AccountStorage, healthCheck: (@Sendable () async -> Bool)?,
                  bugReports: any BugReportService = FixtureBugReports(), telemetry: (any TelemetryTransport)? = nil)
    where Backend: AuthService & ProfileService & ExperienceService & ListService & RankingService & MemoryService & MediaService
        & SocialService & FeedService & NotificationService & SettingsService & TravelService & AccountService & PlanService {
        self.options = options
        self.isFixture = isFixture
        self.isConfigured = isConfigured
        self.auth = backend
        self.profiles = backend
        self.places = places
        self.experiences = backend
        self.lists = backend
        self.ranking = backend
        self.memories = backend
        self.media = backend
        self.social = backend
        self.feed = backend
        self.notifications = backend
        self.settings = backend
        self.travel = backend
        self.account = backend
        self.plans = backend
        self.storage = storage
        self.location = LocationService(simulated: options.simulateLocation)
        self.images = ImageStore(media: backend)
        self.offline = OfflinePlaces(storage: storage)
        self.offlineMaps = OfflineMaps(storage: storage)
        self.healthCheck = healthCheck
        self.bugReports = bugReports
        self.telemetry = telemetry
    }

    func backendIsHealthy() async -> Bool {
        await healthCheck?() ?? true
    }

    func makeLogRequest(experienceID: UUID, mode preferredMode: LogRequest.Mode? = nil) async throws -> LogRequest {
        let detail: ExperienceDetail
        do { detail = try await experiences.detail(experienceID: experienceID) }
        // No connection: the copy kept on the phone is enough to log it (the log then waits on the phone too).
        catch where error.isConnectionProblem { guard let saved = offline.detail(experienceID) else { throw error }; detail = saved }
        let mode = preferredMode ?? (detail.myRating == nil ? .firstLog : .addVisit)
        if mode == .rerank && detail.myRating == nil { throw RoamError.notFound }
        return LogRequest(experience: detail.summary, mode: mode,
                          suggestedCategory: detail.myRating?.category ?? detail.summary.category,
                          destinationTimeZone: detail.timeZoneIdentifier,
                          categoryLocked: detail.categoryLocked || mode != .firstLog,
                          existingVisit: mode == .rerank ? detail.myVisits.sorted(by: Visit.historyOrder).first : nil)
    }

    static func make(options: LaunchOptions = .current()) -> AppServices {
        let storage = AccountStorage()
        if options.resetLocalState {
            storage.clearAll()
            UserDefaults.standard.removeObject(forKey: "roam.lastEmail")
        }
        #if ROAM_FIXTURES
        if options.backend == .fixture {
            let backend = FixtureBackend(scenario: options.fixtureScenario, signedInHandle: options.fixtureAccount,
                                         latencyMilliseconds: options.fixtureLatencyMilliseconds)
            let delays = options.fixtureScenario == "search-race" ? ["har": 1_200] : [:]
            let places = FixturePlaceProvider(catalog: backend.catalog, latencyMilliseconds: options.fixtureLatencyMilliseconds, queryDelays: delays)
            return AppServices(options: options, isFixture: true, isConfigured: true, backend: backend, places: places,
                               storage: storage, healthCheck: nil)
        }
        #endif
        let config = AppConfig.fromBundle()
        let backend = SupabaseBackend(config: config ?? AppConfig(supabaseURL: URL(string: "http://127.0.0.1:54321")!, publishableKey: "unconfigured"))
        return AppServices(options: options, isFixture: false, isConfigured: config != nil, backend: backend,
                           places: MapKitPlaceSearchProvider(), storage: storage,
                           healthCheck: { await backend.health() },
                           bugReports: backend, telemetry: options.uiTesting || config == nil ? nil : backend)
    }
}
