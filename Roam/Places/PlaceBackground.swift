import MapKit
import SwiftUI

/// Apple Maps' own listing for a Roam place, used to find its Look Around imagery. MapKit shares no listing
/// photos or descriptions with apps.
@MainActor
enum AppleMapsLookup {
    private static var items: [UUID: MKMapItem] = [:]

    /// The listing by its Apple Maps identifier, or else the nearest search match with the same name.
    static func mapItem(for place: ExperienceSummary) async -> MKMapItem? {
        if let cached = items[place.id] { return cached }
        var found: MKMapItem?
        if let raw = place.providerPlaceID, let identifier = MKMapItem.Identifier(rawValue: raw) {
            found = try? await MKMapItemRequest(mapItemIdentifier: identifier).mapItem
        }
        if found == nil {
            let request = MKLocalSearch.Request()
            request.naturalLanguageQuery = place.name
            request.region = MKCoordinateRegion(center: place.coordinate, latitudinalMeters: 3_000, longitudinalMeters: 3_000)
            let target = CLLocation(latitude: place.latitude, longitude: place.longitude)
            let matches = (try? await MKLocalSearch(request: request).start().mapItems) ?? []
            found = matches
                .map { ($0, $0.placemark.location?.distance(from: target) ?? .infinity) }
                .filter { $0.1 < 500 }
                .min { $0.1 < $1.1 }?.0
        }
        if let found { items[place.id] = found }
        return found
    }

    /// The Look Around scene at the spot, where Apple has street-level imagery of it.
    static func lookAroundScene(item: MKMapItem?, coordinate: CLLocationCoordinate2D) async -> MKLookAroundScene? {
        if let item, let scene = try? await MKLookAroundSceneRequest(mapItem: item).scene { return scene }
        return try? await MKLookAroundSceneRequest(coordinate: coordinate).scene
    }

}

/// A small square picture for a list row: the place's own photo, else a Look Around still of the spot, else
/// its category symbol. Apple Maps doesn't share listing photos, so Look Around is the only Apple picture.
struct PlaceThumbnail: View {
    let id: String
    /// A photo from a Roam visit, which leads when there is one.
    var path: String? = nil
    var url: URL?
    let coordinate: CLLocationCoordinate2D
    var symbol = "mappin"
    var size: CGFloat = 64

    @MainActor private static var stills: [String: UIImage] = [:]
    @State private var still: UIImage?

    var body: some View {
        Roam.fill
            .frame(width: size, height: size)
            .overlay {
                if let path {
                    RemoteImageView(path: path, accessibilityLabel: "", shownSize: size)
                } else if let url {
                    WebImage(url: url, shownSize: size) { Roam.fill } failure: { Image(systemName: symbol).foregroundStyle(Roam.inkMuted) }
                } else if let still {
                    Image(uiImage: still).resizable().scaledToFill()
                } else {
                    Image(systemName: symbol).foregroundStyle(Roam.inkMuted)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .accessibilityHidden(true)
            .task(id: id) {
                guard url == nil, path == nil else { return }
                if let cached = Self.stills[id] { still = cached; return }
                guard let scene = try? await MKLookAroundSceneRequest(coordinate: coordinate).scene else { return }
                let options = MKLookAroundSnapshotter.Options()
                options.size = CGSize(width: size * 2, height: size * 2)
                if let image = try? await MKLookAroundSnapshotter(scene: scene, options: options).snapshot.image {
                    Self.stills[id] = image
                    still = image
                }
            }
    }
}

@MainActor enum WebImageCache {
    /// Google and Wikipedia pictures ready to draw: up to 80 MB unpacked, least recently used first out. The downloaded
    /// files themselves sit in `URLCache` for as long as their headers allow.
    static let images = ImageMemoryCache<URL>(megabytes: 80)
    /// Small versions for list thumbnails (`SmallImage`), keyed by link and size.
    static let smallImages = ImageMemoryCache<String>(megabytes: 20)

    /// What's in memory for a spot `maxPixel` wide: the full picture if it's unpacked, else the small version.
    static func cached(_ url: URL, maxPixel: Int?) -> UIImage? {
        guard let maxPixel else { return images[url] }
        return images[url] ?? smallImages["\(url.absoluteString)@\(maxPixel)"]
    }

    static func store(_ image: UIImage, for url: URL, maxPixel: Int?) {
        if let maxPixel { smallImages["\(url.absoluteString)@\(maxPixel)"] = image } else { images[url] = image }
    }
    private static var loading: Set<URL> = []

    /// Downloads photos before they're on screen (the next cards in a feed), so they're there when scrolled to. An expired
    /// Google link gets its fresh one now too, rather than when it's first seen.
    static func prefetch(_ urls: [URL], services: AppServices? = nil) {
        for url in urls where images[url] == nil && !loading.contains(url) {
            loading.insert(url)
            Task(priority: .utility) {
                defer { loading.remove(url) }
                if let image = await download(GooglePhotoRefresh.replacements[url] ?? url) { images[url] = image; return }
                guard let services, GooglePhotoRefresh.isGoogle(url), let fresh = await GooglePhotoRefresh.fresh(for: url, services: services),
                      let image = await download(fresh) else { return }
                images[url] = image
            }
        }
    }

    /// The picture at a link, or nil when it doesn't load (cancelled because the view went away counts as nil too). Each
    /// download is timed as `image.web`, with its host, size and whether it came from the phone's `URLCache`.
    static func download(_ url: URL, maxPixel: Int? = nil) async -> UIImage? {
        let request = URLRequest(url: url)
        let onPhone = URLCache.shared.cachedResponse(for: request) != nil
        var props = ["host": url.host() ?? "?", "from": onPhone ? "phone" : "web"]
        if maxPixel != nil { props["size"] = "small" }
        let span = Log.span("image.web", props)
        guard let (data, response) = try? await URLSession.shared.data(for: request) else {
            if !Task.isCancelled { span.end(["ok": "false"]) }
            return nil
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 200
        guard (200..<300).contains(status),
              let image = maxPixel.map({ SmallImage.decode(data, maxPixel: $0) }) ?? UIImage(data: data) else {
            span.end(["ok": "false", "status": "\(status)"])
            return nil
        }
        span.end(["kb": "\(data.count / 1024)"])
        return image
    }
}

/// A web photo that keeps trying: a download cut off by scrolling away starts again when the view comes back,
/// where `AsyncImage` would give up for good. Downloads are shared and cached across the app.
struct WebImage<Placeholder: View, Failure: View>: View {
    let url: URL
    /// Set for small spots (list thumbnails): unpacked at this size instead of in full (`SmallImage`).
    var shownSize: CGFloat? = nil
    @ViewBuilder var placeholder: () -> Placeholder
    @ViewBuilder var failure: () -> Failure
    /// Called once the photo shows, or once it's given up on.
    var onSettled: (() -> Void)? = nil
    @Environment(\.displayScale) private var displayScale
    private var maxPixel: Int? { shownSize.flatMap { SmallImage.step(points: $0, scale: displayScale) } }

    @State private var image: UIImage?
    @State private var failed = false
    @Environment(AppServices.self) private var services: AppServices?

    var body: some View {
        ZStack {
            // A photo already downloaded shows on the first frame, not after a blank one.
            if let image = image ?? WebImageCache.cached(url, maxPixel: maxPixel) {
                Image(uiImage: image).resizable().scaledToFill()
            } else if failed {
                failure()
            } else {
                placeholder()
            }
        }
        .task(id: url) {
            if let cached = WebImageCache.cached(url, maxPixel: maxPixel) { image = cached; return }
            image = nil
            failed = false
            if let loaded = await WebImageCache.download(GooglePhotoRefresh.replacements[url] ?? url, maxPixel: maxPixel) {
                WebImageCache.store(loaded, for: url, maxPixel: maxPixel)
                image = loaded
                return
            }
            guard !Task.isCancelled else { return }
            // Google's photo links expire: ask for a fresh one (saved for everyone) and try that before giving up.
            if let services, GooglePhotoRefresh.isGoogle(url), let fresh = await GooglePhotoRefresh.fresh(for: url, services: services),
               let loaded = await WebImageCache.download(fresh, maxPixel: maxPixel) {
                WebImageCache.store(loaded, for: url, maxPixel: maxPixel)
                image = loaded
                return
            }
            if !Task.isCancelled { failed = true }
        }
        .onChange(of: image != nil || failed, initial: true) { _, settled in if settled { onSettled?() } }
    }

}

/// Fresh links for Google photos whose links have expired, asked for at most once per link while the app is open.
@MainActor
enum GooglePhotoRefresh {
    /// Expired link to its fresh one.
    static var replacements: [URL: URL] = [:]
    private static var asked: [URL: Task<URL?, Never>] = [:]

    static func isGoogle(_ url: URL) -> Bool {
        guard let host = url.host() else { return false }
        return host.hasSuffix("googleusercontent.com") || host.hasSuffix("googleapis.com")
    }

    static func fresh(for url: URL, services: AppServices) async -> URL? {
        if let known = replacements[url] { return known }
        if let pending = asked[url] { return await pending.value }
        let plans = services.plans
        let task = Task { @MainActor () -> URL? in
            if let fresh = await plans.refreshGooglePhoto(url) { return fresh }
            // A city's or country's photo remembered on the phone from an older lookup: ask for its current one instead.
            return await AreaPhotos.recover(url, services: services)
        }
        asked[url] = task
        let fresh = await task.value
        if let fresh { replacements[url] = fresh }
        Log.action("photo.refreshed_expired", ["found": fresh == nil ? "no" : "yes"])
        return fresh
    }
}

/// A small map of where a place is, with a pin, for places without a photo. It doesn't move; tapping goes to
/// whatever the card opens.
struct MapStill: View {
    @Environment(ConnectionMonitor.self) private var connection
    let coordinate: CLLocationCoordinate2D
    /// The place's category symbol, drawn in the pin as on its own page.
    var symbol = "mappin"
    var tint: Color = .red
    /// Room kept clear at the bottom for a card's name and line: the pin and Apple's Maps mark sit above it.
    var textInset: CGFloat = 0

    var body: some View {
        // Offline the live map would be blank: a plain tile with the place's icon instead.
        if connection.isOnline { live } else {
            ZStack {
                Roam.fill
                Image(systemName: symbol).font(.title2).foregroundStyle(Roam.inkMuted)
                    .padding(.bottom, textInset)
            }
            .accessibilityHidden(true)
        }
    }

    private var live: some View {
        Map(initialPosition: .region(MKCoordinateRegion(center: coordinate, latitudinalMeters: 900, longitudinalMeters: 900)),
            interactionModes: []) {
            Marker("", systemImage: symbol, coordinate: coordinate).tint(tint)
        }
        .safeAreaPadding(.bottom, textInset)
        // Apple Maps colour, softened under a card's text so the name stays readable.
        .mapStyle(.standard(elevation: .realistic, emphasis: textInset > 0 ? .muted : .automatic,
                            pointsOfInterest: textInset > 0 ? .excludingAll : .all))
        .allowsHitTesting(false)
        .accessibilityLabel("Map of where it is")
    }
}

/// One picture of a place: Apple's Look Around, its linked photo, or a photo from someone's visit.
enum PlaceGalleryItem: Identifiable {
    case lookAround(MKLookAroundScene)
    case photo(URL, credit: String?)
    /// A photo someone uploaded with their visit, credited to them ("You" for your own) like Google's.
    case visitPhoto(path: String, credit: String? = nil)

    var id: String {
        switch self {
        case .lookAround: return "look-around"
        case .photo(let url, _): return url.absoluteString
        case .visitPhoto(let path, _): return path
        }
    }
}

/// A gallery's size: square and as wide as its card, or 220 points tall. Only a square one gets an aspect ratio; given
/// none, `.aspectRatio` falls back to the content's own size, which a paged view doesn't have, and the pictures vanish.
private struct GallerySize: ViewModifier {
    let square: Bool
    func body(content: Content) -> some View {
        if square { content.aspectRatio(1, contentMode: .fit) } else { content.frame(height: 220) }
    }
}

/// A place's pictures: its photo first, then photos from visits. Swipe between them, with dots
/// below, and a Look Around button opens Apple's street-level view of the spot.
struct PlaceGallery: View {
    let items: [PlaceGalleryItem]
    let placeName: String
    var lookAround: MKLookAroundScene?
    var onOpenVisitPhoto: ((String) -> Void)? = nil
    /// Square, as wide as its card (a friend's own photos on the Friends tab); otherwise 220 points tall.
    var square = false
    /// Something set into the bottom of the picture, above the dots.
    var bottomAccessory: AnyView? = nil
    /// Concentric with a card around it (its 38-point corners less a 16-point inset); squarer on its own (Friends).
    var cornerRadius: CGFloat = 24

    @State private var index = 0
    @State private var showsLookAround = false

    private var current: PlaceGalleryItem? { items.isEmpty ? nil : items[min(index, items.count - 1)] }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            ZStack {
                // Swipe between pictures; the dots show where you are.
                TabView(selection: $index) {
                    ForEach(Array(items.enumerated()), id: \.element.id) { offset, item in
                        page(item).tag(offset)
                    }
                }
                .tabViewStyle(.page(indexDisplayMode: .never))
                .background(Roam.fill)
                .frame(maxWidth: .infinity)
                .modifier(GallerySize(square: square))
                // Concentric with the card around it: its 38-point corners less the 16-point inset.
                .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
                if let bottomAccessory {
                    bottomAccessory
                        .padding(.horizontal, Theme.Spacing.m)
                        .padding(.bottom, items.count > 1 ? Theme.Spacing.s + 27 : Theme.Spacing.m)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                }
                if items.count > 1 {
                    HStack(spacing: 6) {
                        ForEach(items.indices, id: \.self) { offset in
                            Circle().fill(.white.opacity(offset == min(index, items.count - 1) ? 1 : 0.5)).frame(width: 7, height: 7)
                        }
                    }
                    .padding(.horizontal, 8).padding(.vertical, 6)
                    .background(Capsule().fill(.black.opacity(0.35)))
                    .frame(maxHeight: .infinity, alignment: .bottom)
                    .padding(.bottom, Theme.Spacing.s)
                    .accessibilityElement()
                    .accessibilityLabel("Picture \(min(index, items.count - 1) + 1) of \(items.count)")
                }
                if let lookAround, !items.contains(where: { if case .lookAround = $0 { return true } else { return false } }) {
                    Button { showsLookAround = true } label: {
                        Image(systemName: "binoculars.fill")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(.white)
                            .frame(width: 34, height: 34)
                            .background(Circle().fill(.black.opacity(0.55)))
                            .frame(width: Theme.minimumHitTarget, height: Theme.minimumHitTarget)
                    }
                    .buttonStyle(.plain)
                    .padding(Theme.Spacing.xs)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                    .lookAroundViewer(isPresented: $showsLookAround, initialScene: lookAround)
                    .accessibilityLabel("Look Around")
                    .tapID("place-look-around")
                }
            }
            .frame(height: square ? nil : 220)
            switch current {
            case .lookAround:
                Text("Tap to look around in Apple Maps").font(.caption2).foregroundStyle(Roam.inkMuted)
            case .photo(_, let credit?), .visitPhoto(_, let credit?):
                Text("Photo: \(credit)").font(.caption2).foregroundStyle(Roam.inkMuted)
            default:
                EmptyView()
            }
        }
    }

    @ViewBuilder private func page(_ item: PlaceGalleryItem) -> some View {
        switch item {
        case .lookAround(let scene):
            LookAroundPreview(initialScene: scene, allowsNavigation: true, badgePosition: .bottomTrailing)
                .accessibilityLabel("Look Around at \(placeName)")
        case .photo(let url, _):
            PlacePhotoView(url: url, label: "Photo of \(placeName)", height: 220, showsCredit: false, cornerRadius: 0)
        case .visitPhoto(let path, _):
            if let onOpenVisitPhoto {
                Button { onOpenVisitPhoto(path) } label: {
                    RemoteImageView(path: path, accessibilityLabel: "Photo from a visit to \(placeName)")
                }.tapID("placebackground.photo-from-a-visit-to")
                .buttonStyle(.plain)
                .accessibilityHint("Opens the photo viewer")
            } else {
                RemoteImageView(path: path, accessibilityLabel: "Photo from a visit to \(placeName)")
            }
        }
    }
}

/// A city's Wikipedia summary and lead photo.
struct CityGuide: Hashable, Codable {
    var title: String
    var extract: String
    var photoURL: URL?
    var pageURL: URL?

    private struct Summary: Decodable {
        struct Image: Decodable { var source: URL }
        struct Coordinates: Decodable { var lat: Double; var lon: Double }
        struct Pages: Decodable { struct Page: Decodable { var page: URL }; var mobile: Page? }
        var type: String
        var title: String
        var extract: String
        var thumbnail: Image?
        var coordinates: Coordinates?
        var content_urls: Pages?
    }

    /// What Wikipedia gave for a name, including that it had nothing, and when.
    private struct Saved: Codable {
        var guide: CityGuide?
        var at: Date
        /// Articles barely change, so a found one is kept a month; a miss is tried again after a few days.
        var isCurrent: Bool { Date().timeIntervalSince(at) < (guide == nil ? 3 : 30) * 24 * 3600 }
    }

    /// Kept on the phone across launches (Wikipedia's text and photos are freely licensed, credited where shown), so a
    /// page opens with its blurb instead of asking Wikipedia again: finding the right article can take several requests.
    @MainActor private static var cache: [String: Saved] = loadSaved()
    private static let savedFile = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("wikipedia-guides.json")
    /// The most recent this many are kept; each is a paragraph of text.
    private static let keepAtMost = 500

    @MainActor private static func loadSaved() -> [String: Saved] {
        guard let data = try? Data(contentsOf: savedFile),
              let saved = try? JSONDecoder().decode([String: Saved].self, from: data) else { return [:] }
        return saved.filter { $0.value.isCurrent }
    }

    @MainActor private static func remember(_ guide: CityGuide?, for key: String) {
        cache[key] = Saved(guide: guide, at: Date())
        if cache.count > keepAtMost {
            for old in cache.sorted(by: { $0.value.at < $1.value.at }).prefix(cache.count - keepAtMost) { cache[old.key] = nil }
        }
        // Several lookups finish together (Discover's ten); one write a moment later saves them all, in order.
        guard !saveScheduled else { return }
        saveScheduled = true
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1))
            saveScheduled = false
            let snapshot = cache
            await Task.detached(priority: .utility) {
                if let data = try? JSONEncoder().encode(snapshot) { try? data.write(to: savedFile, options: .atomic) }
            }.value
        }
    }

    @MainActor private static var saveScheduled = false

    /// Tries the plain name, then the name with its region and country, and keeps only an article whose
    /// coordinates are near the city, so "Paris" in Ontario doesn't get the French capital.
    @MainActor static func load(name: String, region: String?, country: String?, coordinate: CLLocationCoordinate2D,
                                 within: CLLocationDistance = 80_000) async -> CityGuide? {
        // The distance is part of the key: a place's page accepts only an article pinned close by, a city's one further off.
        let key = "\(name)|\(region ?? "")|\(country ?? "")|\(Int(within))"
        if let saved = cache[key], saved.isCurrent { return saved.guide }
        // Discover looks blurbs up ahead of time; a page opened meanwhile waits for that search instead of starting another.
        if let running = inFlight[key] { return await running.value }
        let lookup = Task { await search(key: key, name: name, region: region, country: country, coordinate: coordinate, within: within) }
        inFlight[key] = lookup
        defer { inFlight[key] = nil }
        return await lookup.value
    }

    @MainActor private static var inFlight: [String: Task<CityGuide?, Never>] = [:]

    @MainActor private static func search(key: String, name: String, region: String?, country: String?,
                                          coordinate: CLLocationCoordinate2D, within: CLLocationDistance) async -> CityGuide? {
        // How long finding the article took and how many Wikipedia requests it needed (answers kept on the phone aren't logged).
        let span = Log.span("load.wikipedia")
        var requests = 0
        let target = CLLocation(latitude: coordinate.latitude, longitude: coordinate.longitude)
        // Somewhere saved without its location can't be checked by distance; then the article's title has to be its name.
        let located = CLLocationCoordinate2DIsValid(coordinate) && !(coordinate.latitude == 0 && coordinate.longitude == 0)
        // "New York" is the state's article, so "New York City" is tried too; then the article near the place whose title
        // is its name ("Waterloo, Ontario"); then what Wikipedia's own search finds for the name and where it is.
        var titles = [name, region.map { "\(name), \($0)" }, country.map { "\(name), \($0)" }, "\(name) City"].compactMap({ $0 })
        var next: [() async -> [String]?] = [
            { located ? await nearbyTitles(named: name, at: coordinate) : [] },
            { await searchTitles([name, region, country].compactMap { $0 }.joined(separator: " ")) },
        ]
        var tried = Set<String>()
        // Whether any request didn't get an answer (offline, say): then "no article" isn't known, so it isn't remembered.
        var failed = false
        while true {
            if titles.isEmpty {
                guard !next.isEmpty else { break }
                requests += 1
                if let found = await next.removeFirst()() { titles = found } else { failed = true }
                continue
            }
            let title = titles.removeFirst()
            guard tried.insert(title).inserted else { continue }
            requests += 1
            let answer = await fetch(title)
            if answer.failed { failed = true }
            guard let summary = answer.summary, summary.type == "standard" else { continue }
            if located {
                guard let at = summary.coordinates, CLLocation(latitude: at.lat, longitude: at.lon).distance(from: target) < within else { continue }
            } else {
                let normalized = GeographyKey.normalize(summary.title)
                guard normalized == GeographyKey.normalize(name) || normalized.hasPrefix(GeographyKey.normalize(name) + " ") else { continue }
            }
            // Wikimedia serves any width of a thumbnail by changing the size in its path.
            var photo = summary.thumbnail.flatMap { URL(string: $0.source.absoluteString.replacingOccurrences(of: #"/\d+px-"#, with: "/960px-", options: .regularExpression)) }
            // A city-state's article (Singapore, Hong Kong) leads with its flag; its tourism article usually leads with a
            // view of the place, and failing that the article's first real photo.
            if let lead = photo, !isPhotograph(lead.lastPathComponent) {
                requests += 1
                if let tourism = await fetch("Tourism in \(summary.title)").summary?.thumbnail?.source, isPhotograph(tourism.lastPathComponent) {
                    photo = URL(string: tourism.absoluteString.replacingOccurrences(of: #"/\d+px-"#, with: "/960px-", options: .regularExpression))
                } else {
                    requests += 1
                    photo = await firstPhoto(in: summary.title)
                }
            }
            let guide = CityGuide(title: summary.title, extract: summary.extract, photoURL: photo, pageURL: summary.content_urls?.mobile?.page)
            remember(guide, for: key)
            span.end(["found": "true", "requests": "\(requests)"])
            return guide
        }
        // No article found. If a request failed, that isn't known yet, so it isn't remembered as a miss.
        if !failed, !Task.isCancelled { remember(nil, for: key) }
        span.end(["found": "false", "requests": "\(requests)", "ok": failed ? "false" : "true"])
        return nil
    }

    /// Nil when Wikipedia didn't answer.
    private static func nearbyTitles(named name: String, at coordinate: CLLocationCoordinate2D) async -> [String]? {
        struct Geo: Decodable { struct Query: Decodable { struct Page: Decodable { var title: String }; var geosearch: [Page] }; var query: Query }
        guard let url = URL(string: "https://en.wikipedia.org/w/api.php?action=query&list=geosearch&gscoord=\(coordinate.latitude)%7C\(coordinate.longitude)&gsradius=10000&gslimit=50&format=json") else { return [] }
        var request = URLRequest(url: url)
        request.setValue("Roam/1.0 (iOS travel app)", forHTTPHeaderField: "User-Agent")
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        guard let geo = try? JSONDecoder().decode(Geo.self, from: data) else { return [] }
        return geo.query.geosearch.map(\.title).filter { $0 == name || $0.hasPrefix("\(name), ") }
    }

    /// The top few articles Wikipedia's search finds for some words ("Kitchener ON Canada"); nil when it didn't answer.
    private static func searchTitles(_ words: String) async -> [String]? {
        struct Found: Decodable { struct Query: Decodable { struct Hit: Decodable { var title: String }; var search: [Hit] }; var query: Query }
        guard let words = words.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
              let url = URL(string: "https://en.wikipedia.org/w/api.php?action=query&list=search&srsearch=\(words)&srlimit=5&format=json") else { return [] }
        var request = URLRequest(url: url)
        request.setValue("Roam/1.0 (iOS travel app)", forHTTPHeaderField: "User-Agent")
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        guard let found = try? JSONDecoder().decode(Found.self, from: data) else { return [] }
        return found.query.search.map(\.title)
    }

    /// Flags, coats of arms, maps and drawings aren't photos of a place.
    private static func isPhotograph(_ file: String) -> Bool {
        let name = file.lowercased()
        return !(name.contains(".svg") || ["flag_of", "coat_of_arms", "emblem", "seal_of", "map", "locator", "location"].contains { name.contains($0) })
    }

    private static func firstPhoto(in title: String) async -> URL? {
        struct MediaList: Decodable {
            struct Item: Decodable { struct Source: Decodable { var src: String }; var title: String; var type: String; var srcset: [Source]? }
            var items: [Item]
        }
        let path = title.replacingOccurrences(of: " ", with: "_").addingPercentEncoding(withAllowedCharacters: .urlPathAllowed.subtracting(CharacterSet(charactersIn: "/")))
        guard let path, let url = URL(string: "https://en.wikipedia.org/api/rest_v1/page/media-list/\(path)") else { return nil }
        var request = URLRequest(url: url)
        request.setValue("Roam/1.0 (iOS travel app)", forHTTPHeaderField: "User-Agent")
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let list = try? JSONDecoder().decode(MediaList.self, from: data),
              let item = list.items.first(where: { $0.type == "image" && isPhotograph($0.title) }),
              let src = item.srcset?.last?.src else { return nil }
        return URL(string: src.hasPrefix("//") ? "https:\(src)" : src)
    }

    /// An article's summary; `failed` when Wikipedia didn't answer at all (a missing article is an answer).
    private static func fetch(_ title: String) async -> (summary: Summary?, failed: Bool) {
        let path = title.replacingOccurrences(of: " ", with: "_").addingPercentEncoding(withAllowedCharacters: .urlPathAllowed.subtracting(CharacterSet(charactersIn: "/")))
        guard let path, let url = URL(string: "https://en.wikipedia.org/api/rest_v1/page/summary/\(path)") else { return (nil, false) }
        var request = URLRequest(url: url)
        request.setValue("Roam/1.0 (iOS travel app)", forHTTPHeaderField: "User-Agent")
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              let status = (response as? HTTPURLResponse)?.statusCode else { return (nil, true) }
        // 404 is "no such article"; any other non-200 (rate limited, server trouble) is a failure to try again later.
        guard status == 200 else { return (nil, status != 404) }
        return (try? JSONDecoder().decode(Summary.self, from: data), false)
    }
}

/// About a city, from Wikipedia. Shows nothing when no matching article is found.
struct CityGuideCard: View {
    let name: String
    var region: String?
    var country: String?
    let coordinate: CLLocationCoordinate2D
    var showsPhoto = true
    /// How far the article's own coordinates may be from here; a country's sit at its capital.
    var within: CLLocationDistance = 80_000
    /// The gap its stack puts before it, taken back while there's no article so nothing shows (a place's page).
    var emptySpacing: CGFloat = 0

    @State private var guide: CityGuide?
    @Environment(\.openURL) private var openURL

    var body: some View {
        // A stack, not a Group: a Group with nothing in it yet would never run the task that loads it.
        VStack(spacing: 0) {
            if let guide, !showsPhoto {
                // Under a city's own header: just the blurb, no card or title.
                VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
                    Text(guide.extract).font(.subheadline).foregroundStyle(Roam.ink).lineLimit(6)
                    HStack(spacing: Theme.Spacing.s) {
                        Text("From Wikipedia").font(.caption).foregroundStyle(Roam.inkMuted)
                        if let page = guide.pageURL {
                            Button("Read more") { openURL(page) }.font(.caption.weight(.semibold))
                                .tapID("city-guide-more")
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityIdentifier("city-guide")
            } else if let guide {
                VStack(alignment: .leading, spacing: Theme.Spacing.m) {
                    if showsPhoto, let photo = guide.photoURL {
                        PlacePhotoView(url: photo, credit: "Wikimedia Commons", label: "Photo of \(guide.title)", placeholderSymbol: "building.2", height: 180)
                    }
                    Text("About \(name)").font(.roamTitle(.title3)).accessibilityAddTraits(.isHeader)
                    Text(guide.extract).font(.subheadline).foregroundStyle(Roam.ink).lineLimit(7)
                    HStack {
                        Text("From Wikipedia").font(.caption).foregroundStyle(Roam.inkMuted)
                        Spacer()
                        if let page = guide.pageURL {
                            Button("Read more") { openURL(page) }.font(.caption.weight(.semibold))
                                .tapID("city-guide-more")
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .roamCard()
                .accessibilityIdentifier("city-guide")
            }
        }
        .padding(.top, guide == nil ? -emptySpacing : 0)
        .task(id: "\(name)|\(region ?? "")|\(country ?? "")") {
            guide = await CityGuide.load(name: name, region: region, country: country, coordinate: coordinate, within: within)
        }
    }
}

/// Photos of towns, cities and countries come from their own Google entries, Wikipedia's only when Google has none.
/// Each is asked for once a session.
@MainActor
enum AreaPhotos {
    typealias Photo = (url: URL, credit: String?)
    private static var cache: [String: Photo?] = loadSaved()

    /// Found photos are remembered on the phone for a few days, so cards open with their photo after a restart instead of
    /// asking again first (an expired link is refreshed when it fails to load).
    private static let savedKey = "areaPhotos.v1"
    private static let keepFor: TimeInterval = 3 * 24 * 3600

    private static func loadSaved() -> [String: Photo?] {
        guard let saved = UserDefaults.standard.dictionary(forKey: savedKey) as? [String: [String: Any]] else { return [:] }
        var found: [String: Photo?] = [:]
        for (key, entry) in saved {
            guard let at = entry["at"] as? Double, Date().timeIntervalSince1970 - at < keepFor,
                  let link = entry["url"] as? String, let url = URL(string: link) else { continue }
            found[key] = .some((url, entry["credit"] as? String))
        }
        return found
    }

    private static func save(_ key: String, _ photo: Photo?) {
        guard let photo else { return }
        var saved = UserDefaults.standard.dictionary(forKey: savedKey) as? [String: [String: Any]] ?? [:]
        saved[key] = ["url": photo.url.absoluteString, "credit": photo.credit ?? "", "at": Date().timeIntervalSince1970]
        UserDefaults.standard.set(saved, forKey: savedKey)
    }

    static func city(_ services: AppServices, name: String, region: String?, country: String?,
                     coordinate: CLLocationCoordinate2D) async -> Photo? {
        let fullName = [name, region, country].compactMap { $0 }.filter { !$0.isEmpty }.uniqued().joined(separator: ", ")
        let key = "city|\(fullName.lowercased())"
        if let known = cache[key] { return known }
        var found = await services.plans.cityPhoto(fullName: fullName)
        if found == nil, let wiki = await CityGuide.load(name: name, region: region, country: country, coordinate: coordinate)?.photoURL {
            found = (wiki, "Wikipedia")
        }
        cache[key] = .some(found)
        save(key, found)
        return found
    }

    /// A remembered city or country photo whose link no longer loads: forget it and look the area up again (the server
    /// hands back its current photo), returning the new link.
    static func recover(_ url: URL, services: AppServices) async -> URL? {
        guard let key = cache.first(where: { $0.value?.url == url })?.key else { return nil }
        cache[key] = nil
        forgetSaved(key)
        let found: Photo?
        if key.hasPrefix("country|") {
            let code = String(key.dropFirst("country|".count))
            found = await services.plans.countryPhoto(code: code, region: nil, name: CountryName.display(code: code))
        } else {
            found = await services.plans.cityPhoto(fullName: String(key.dropFirst("city|".count)))
        }
        guard let found, found.url != url else { return nil }
        cache[key] = .some(found)
        save(key, found)
        return found.url
    }

    private static func forgetSaved(_ key: String) {
        var saved = UserDefaults.standard.dictionary(forKey: savedKey) as? [String: [String: Any]] ?? [:]
        saved[key] = nil
        UserDefaults.standard.set(saved, forKey: savedKey)
    }

    static func country(_ services: AppServices, code: String) async -> Photo? {
        let key = "country|\(code.uppercased())"
        if let known = cache[key] { return known }
        let found = await services.plans.countryPhoto(code: code.uppercased(), region: nil, name: CountryName.display(code: code))
        cache[key] = .some(found)
        save(key, found)
        return found
    }
}

/// A city's photo (or, given its code, a country's), else the given photo, else a map of the spot.
struct AreaPhoto: View {
    let name: String
    var region: String?
    var country: String?
    /// Set for a country's own photo instead of a city's.
    var countryCode: String?
    let coordinate: CLLocationCoordinate2D
    var fallbackURL: URL?
    var symbol = "mappin"
    let height: CGFloat

    @Environment(AppServices.self) private var services
    @State private var photo: AreaPhotos.Photo?

    var body: some View {
        PlacePhotoView(url: photo?.url ?? fallbackURL, label: "Photo of \(name)", placeholderSymbol: symbol, height: height,
                       showsCredit: false, cornerRadius: 0, location: coordinate)
            .task(id: "\(countryCode ?? "")|\(name)") {
                if let countryCode { photo = await AreaPhotos.country(services, code: countryCode) }
                else { photo = await AreaPhotos.city(services, name: name, region: region, country: country, coordinate: coordinate) }
            }
    }
}
