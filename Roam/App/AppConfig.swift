import Foundation

/// Public client configuration from Info.plist (populated by Config/*.xcconfig).
/// Contains only the API URL and publishable key; RLS protects everything behind them.
struct AppConfig: Equatable, Sendable {
    let supabaseURL: URL
    let publishableKey: String

    static func fromBundle(_ bundle: Bundle = .main) -> AppConfig? {
        guard let urlString = bundle.object(forInfoDictionaryKey: "RoamSupabaseURL") as? String,
              let url = URL(string: urlString), url.scheme != nil,
              let key = bundle.object(forInfoDictionaryKey: "RoamSupabasePublishableKey") as? String,
              !key.isEmpty, !key.hasPrefix("<"), !key.hasPrefix("$(")
        else { return nil }
        return AppConfig(supabaseURL: url, publishableKey: key)
    }

    static let authCallbackURL = URL(string: "roam://auth-callback")!
}

/// Public contact points from Info.plist, shown in Settings › Support and Privacy. Release builds
/// refuse to build without them (App Review needs a privacy policy link and a way to reach the
/// operator); Debug builds without them hide the links.
enum PublicLinks {
    static var supportEmail: String? {
        guard let value = string("RoamSupportEmail"), value.contains("@") else { return nil }
        return value
    }

    static var supportMailURL: URL? { supportEmail.flatMap { URL(string: "mailto:\($0)") } }

    static var privacyPolicyURL: URL? {
        guard let value = string("RoamPrivacyPolicyURL"), let url = URL(string: value), url.scheme == "https" else { return nil }
        return url
    }

    /// The Terms of Use page, published beside the privacy policy (`site/terms.html` next to `site/privacy.html`).
    static var termsURL: URL? {
        privacyPolicyURL.map { $0.deletingLastPathComponent().appendingPathComponent("terms.html") }
    }

    private static func string(_ key: String) -> String? {
        guard let value = Bundle.main.object(forInfoDictionaryKey: key) as? String,
              !value.isEmpty, !value.hasPrefix("<"), !value.hasPrefix("$(") else { return nil }
        return value
    }
}

/// Where this copy of Roam came from. The same uploaded build goes to TestFlight and then the App Store, so this is
/// read at run time: TestFlight installs carry a sandbox receipt, App Store installs a production one.
enum BuildChannel {
    /// TestFlight and builds run from Xcode. Beta-only tools (the bug button) show only here.
    static let isTestBuild: Bool = {
        #if DEBUG
        return true
        #else
        // Deprecated since iOS 18 but still answers, synchronously and without a prompt. StoreKit's AppTransaction is
        // the replacement; it's async and can ask for an App Store sign-in, which a launch check shouldn't risk.
        return Bundle.main.appStoreReceiptURL?.lastPathComponent == "sandboxReceipt"
        #endif
    }()
}

/// Debug launch options. Release builds ignore every fixture flag and always use the real backend.
struct LaunchOptions: Equatable, Sendable {
    enum Backend: String, Sendable {
        case supabase
        case fixture
    }

    var backend: Backend = .supabase
    /// Fixture handle to start signed in as (`maya`, `theo`, ...); nil starts signed out.
    var fixtureAccount: String?
    /// Named fixture data variant: `default`, `empty`, `new-account`.
    var fixtureScenario: String = "default"
    /// Artificial fixture latency in milliseconds, to exercise loading states.
    var fixtureLatencyMilliseconds: Int = 0
    var resetLocalState = false
    var uiTesting = false
    var showComponentCatalog = false
    var initialTab: AppTab?
    var simulateLocation: String?
    /// Debug-only: start with the connection marked as down (`-roam-offline`), to see the offline banner.
    var forceOffline = false
    /// Debug-only route pushed after launch (`globe`), for direct visual inspection.
    var initialRoute: String?

    static func current(arguments: [String] = ProcessInfo.processInfo.arguments,
                        hasBackendConfiguration: Bool = AppConfig.fromBundle() != nil) -> LaunchOptions {
        var options = LaunchOptions()
        #if ROAM_FIXTURES
        func value(after flag: String) -> String? {
            guard let index = arguments.firstIndex(of: flag), arguments.indices.contains(index + 1) else { return nil }
            return arguments[index + 1]
        }
        let backend = value(after: "-roam-backend").flatMap(Backend.init(rawValue:))
        if let backend { options.backend = backend }
        #if targetEnvironment(simulator)
        if backend == nil && !hasBackendConfiguration {
            options.backend = .fixture
            options.fixtureAccount = "maya"
            options.fixtureScenario = "social-activities"
        }
        #endif
        if let account = value(after: "-roam-fixture-account") { options.fixtureAccount = account }
        if let scenario = value(after: "-roam-fixture-scenario") { options.fixtureScenario = scenario }
        if let latency = value(after: "-roam-fixture-latency").flatMap(Int.init) { options.fixtureLatencyMilliseconds = latency }
        options.resetLocalState = arguments.contains("-roam-reset-state")
        options.uiTesting = arguments.contains("-roam-ui-testing")
        options.showComponentCatalog = arguments.contains("-roam-component-catalog")
        let startingPoint = value(after: "-roam-initial-tab")
        options.initialTab = startingPoint.flatMap(AppTab.init(rawValue:))
        options.simulateLocation = value(after: "-roam-location")
        options.forceOffline = arguments.contains("-roam-offline")
        options.initialRoute = value(after: "-roam-initial-route")
        // Search, Explore and Profile are screens within Discover, so a test can start on one directly.
        if let startingPoint, ["search", "explore", "profile"].contains(startingPoint) { options.initialRoute = startingPoint }
        #endif
        return options
    }
}
