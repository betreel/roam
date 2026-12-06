import Observation
import SwiftUI

enum AppTab: String, CaseIterable, Hashable, Sendable {
    case forYou = "foryou"
    case friends
    case myPlaces = "myplaces"

    var title: String {
        switch self {
        case .forYou: return "Discover"
        case .friends: return "Friends"
        case .myPlaces: return "Profile"
        }
    }

    var symbolName: String {
        switch self {
        case .forYou: return "safari"
        case .friends: return "person.2"
        case .myPlaces: return "person.crop.circle"
        }
    }
}

enum ListKind: String, Hashable, Sendable, CaseIterable, Identifiable {
    case been
    case want

    var id: String { rawValue }
    var title: String { self == .been ? "Been there" : "Wishlist" }
}

enum FollowSegment: String, Hashable, Sendable, CaseIterable, Identifiable {
    case friends
    case requests

    var id: String { rawValue }
    var title: String { self == .friends ? "Friends" : "Requests" }
}

/// Stable-ID routes pushed onto a tab's navigation stack. Deferred features have no case here.
enum AppRoute: Hashable, Sendable {
    case experience(UUID)
    /// Find people: the accounts search.
    case findPeople
    case ownProfile
    case trip(UUID)
    case placeGroup(title: String, subtitle: String?, ids: [UUID])
    case homeCity(Destination)
    /// A city's page, shared by Discover and My Places; `ownerID` is whose spots it shows (nil for yours).
    case city(Destination, ownerID: UUID? = nil)
    /// The city page for whatever city is at a point; nil for wherever you are now.
    case cityAt(latitude: Double?, longitude: Double?)
    case wishlistCountry(code: String, title: String)
    case country(String)
    /// A state or province: its name, its code in `region` ("ON"), its country and middle.
    case region(Destination)
    case passport(ownerID: UUID, name: String)
    case passportCity(ownerID: UUID, city: PassportCity)
    case lists
    case receivedShares
    case trips
    case wishlist
    case list(UUID)
    /// The lists someone has shared with you, from their profile.
    case sharedLists(name: String, lists: [PlaceList])
    /// Trips you and a friend are both on, from their profile.
    case tripsWith(UUID, name: String)
    /// Everything you and a friend have sent each other, from their profile.
    case sharedBetween(UUID, name: String, focus: UUID? = nil)
    case taste
    case member(UUID)
    case activity(UUID)
    case notifications
    case followGraph(UUID, FollowSegment)
    case memberList(UUID, ListKind)
    case sharedWants(UUID)
    case globe(UUID)
    case newThisYear(UUID, Int)
    /// S19 with a Travel Profile row selected (category, city or country).
    case travelFilter(UUID, TravelFilter)
    case gallery(experienceID: UUID, visitID: UUID?)
    case visitPhoto(experienceID: UUID, visitID: UUID, photoID: UUID)
    case settings
    case editProfile
    case safetyList(SafetyListKind)
    case reportHistory
    case help(HelpTopic)
    case deleteAccount
}

enum MemberProfiles {
    static let available = true
}

enum SafetyListKind: String, Hashable, Sendable {
    case blocked
    case muted
}

enum HelpTopic: String, Hashable, Sendable, CaseIterable, Identifiable {
    case ranking
    case privacy
    case terms
    case support

    var id: String { rawValue }
}

/// Modal presentations; dismissing returns to the invoker.
enum SheetRoute: Identifiable, Hashable {
    case log(LogRequest)
    case logPlace
    case destinationPicker(DestinationPickerPurpose)
    case addToTrip(experienceID: UUID, name: String)
    case addToList(experienceID: UUID, name: String)
    case share(ShareTarget, title: String)
    case researchBrief(Destination)
    /// Add friends from the Friends tab's search bar, sliding up over it.
    case findPeople

    var id: String {
        switch self {
        case .log(let request): return "log-\(request.id)"
        case .logPlace: return "log-place"
        case .findPeople: return "find-people"
        case .destinationPicker(let purpose): return "destination-\(purpose.rawValue)"
        case .addToTrip(let id, _): return "trip-\(id)"
        case .addToList(let id, _): return "list-\(id)"
        case .share(let target, _): return "share-\(target)"
        case .researchBrief(let destination): return "research-\(destination.id)"
        }
    }
}

enum DestinationPickerPurpose: String, Hashable, Sendable {
    case search
    case explore
    case homeCity
}

/// What a Log/Rank again/Add visit sheet was opened for.
struct LogRequest: Hashable, Identifiable, Sendable {
    enum Mode: String, Codable, Hashable, Sendable {
        case firstLog
        case rerank
        case addVisit
        /// Changing a visit you logged: the same screen, filled in with it, saving over it.
        case editVisit
    }

    let id = UUID()
    let experience: ExperienceSummary
    let mode: Mode
    var suggestedCategory: ExperienceCategory?
    var destinationTimeZone: String?
    var categoryLocked = false
    var existingVisit: Visit? = nil
    /// Opens on the visit details, with ranking offered rather than required.
    var startsWithDetails = false
    /// Ranks a place already logged without a feeling (a log saved offline): just the feeling and comparisons, and the
    /// rating joins its latest visit rather than adding one. Starts on `startingFeeling`.
    var ranksExistingLog = false
    var startingFeeling: Sentiment? = nil
}

@MainActor
@Observable
final class AppRouter {
    // Every tab change, push, back and sheet goes into the beta's event trail.
    var selectedTab: AppTab {
        didSet {
            guard selectedTab != oldValue else { return }
            // The tab you left goes back to its main page, scrolled to the top, while it's out of sight, so coming back
            // to it later shows it there already instead of jumping back in front of you.
            paths[oldValue] = []
            requestTop(oldValue)
            updatePageScreen()
            Log.nav("tab", ["to": selectedTab.rawValue, "from": oldValue.rawValue])
        }
    }
    var paths: [AppTab: [AppRoute]] = [:] {
        didSet {
            Self.logPathChanges(from: oldValue, to: paths)
            updatePageScreen()
        }
    }
    var sheet: SheetRoute? {
        didSet {
            if let sheet { Log.nav("sheet.open", ["sheet": sheet.logName, "detail": sheet.logDetail]) }
            else if let oldValue { Log.nav("sheet.close", ["sheet": oldValue.logName]) }
        }
    }

    /// Whether the tabs are on screen (not welcome, sign-in or setup), set by MainTabView.
    var tabsShowing = false {
        didSet { updatePageScreen() }
    }

    /// Tells the event trail which page is on top of the current tab, while the tabs are showing.
    func updatePageScreen() {
        guard tabsShowing else { Telemetry.shared.setPageScreen(nil); return }
        Telemetry.shared.setPageScreen(paths[selectedTab]?.last.map(Self.screenName) ?? Self.rootScreens[selectedTab])
    }

    private static let rootScreens: [AppTab: String] = [.forYou: "foryou-root", .friends: "feed-root", .myPlaces: "myplaces-root"]

    /// The screen name a route's page logs under (the same names as `.screenIdentifier`).
    static func screenName(_ route: AppRoute) -> String {
        let names = ["experience": "experience-detail", "city": "city-page", "cityAt": "city-page", "country": "country-page",
                     "region": "country-page", "member": "profile-root", "ownProfile": "profile-root", "trip": "trip-detail",
                     "list": "place-list-detail", "lists": "place-lists", "sharedLists": "shared-lists", "tripsWith": "trips-with", "sharedBetween": "shared-between", "receivedShares": "received-shares",
                     "trips": "trips", "wishlist": "wishlist", "taste": "taste-editor", "settings": "settings",
                     "editProfile": "edit-profile", "activity": "log-post", "notifications": "notifications",
                     "followGraph": "follow-list", "memberList": "member-lists", "sharedWants": "shared-wants",
                     "globe": "expanded-globe", "travelFilter": "expanded-globe", "newThisYear": "new-this-year-list",
                     "gallery": "visit-gallery", "visitPhoto": "visit-gallery", "passport": "passport",
                     "passportCity": "passport-city", "homeCity": "home-city",
                     "wishlistCountry": "wishlist-country", "placeGroup": "place-group", "findPeople": "find-people",
                     "safetyList": "safety", "reportHistory": "report-history", "help": "help", "deleteAccount": "delete-account"]
        return names[route.logName] ?? route.logName
    }

    private static func logPathChanges(from old: [AppTab: [AppRoute]], to new: [AppTab: [AppRoute]]) {
        for tab in Set(old.keys).union(new.keys) {
            let before = old[tab] ?? [], after = new[tab] ?? []
            guard before != after else { continue }
            if after.count > before.count, let route = after.last {
                Log.nav("push", ["tab": tab.rawValue, "route": route.logName, "detail": route.logDetail, "depth": "\(after.count)"])
            } else if after.isEmpty && before.count > 1 {
                Log.nav("pop_to_root", ["tab": tab.rawValue, "from_depth": "\(before.count)"])
            } else {
                Log.nav("back", ["tab": tab.rawValue, "to": after.last?.logName ?? "root", "depth": "\(after.count)"])
            }
        }
    }

    init(initialTab: AppTab = .forYou) {
        self.selectedTab = initialTab
    }

    func path(for tab: AppTab) -> [AppRoute] { paths[tab] ?? [] }

    func binding(for tab: AppTab) -> Binding<[AppRoute]> {
        Binding(get: { self.paths[tab] ?? [] }, set: { self.paths[tab] = $0 })
    }

    func push(_ route: AppRoute, on tab: AppTab? = nil) {
        let target = tab ?? selectedTab
        if case .member = route, !MemberProfiles.available { return }
        // A profile opened from the Add friends sheet opens on the tab underneath, with the sheet closed.
        if sheet == .findPeople { sheet = nil }
        // A double tap shouldn't stack the same screen twice (back would then seem to do nothing).
        guard paths[target]?.last != route else { return }
        paths[target, default: []].append(route)
    }

    /// Steps back one screen; false when there's nothing to go back to.
    @discardableResult func pop(_ tab: AppTab? = nil) -> Bool {
        let target = tab ?? selectedTab
        guard paths[target]?.isEmpty == false else { return false }
        paths[target]?.removeLast()
        return true
    }

    func popToRoot(_ tab: AppTab? = nil) {
        paths[tab ?? selectedTab] = []
    }

    /// Bumped each time a tab's button is tapped; its home page scrolls back to the top when it changes.
    private(set) var scrollToTopRequests: [AppTab: Int] = [:]

    func requestTop(_ tab: AppTab) {
        scrollToTopRequests[tab, default: 0] += 1
    }

    /// Bumped each time the tab bar is swiped up on a tab; Profile brings its card back up when it changes.
    private(set) var tabBarSwipeUps: [AppTab: Int] = [:]
    /// How far up the finger is while swiping on the tab bar (0 otherwise), so a swiped-away card can follow it.
    var tabBarLift: CGFloat = 0

    func tabBarSwipedUp(_ tab: AppTab) {
        tabBarSwipeUps[tab, default: 0] += 1
    }

    func showFindPeople() { push(.findPeople) }

    /// Set just before opening Add friends when its search should start ready to type.
    var focusFindPeopleSearch = false

    /// The map is a city's page: the one you're in.
    func openExplore() { push(.cityAt(latitude: nil, longitude: nil)) }

    func reset(initialTab: AppTab) {
        paths = [:]
        sheet = nil
        selectedTab = initialTab
    }
}



/// Short names for the event trail: the case name, and its values (ids, a city's name) as detail.
protocol LogNamed {}
extension LogNamed {
    var logName: String { Mirror(reflecting: self).children.first?.label ?? "\(self)" }
    var logDetail: String {
        guard let value = Mirror(reflecting: self).children.first?.value else { return "" }
        return String(String(describing: value).prefix(200))
    }
}
extension AppRoute: LogNamed {}
extension SheetRoute: LogNamed {}
