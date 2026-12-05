import MapKit
import SwiftUI

struct SocialNavigationRow: View {
    let title: String
    let symbol: String
    var subtitle: String? = nil
    /// A line of its own under the subtitle (a friend's note with what they sent).
    var note: String? = nil
    var place: ExperienceSummary? = nil
    /// A city someone sent: its photo, like a city card.
    var city: Destination? = nil
    var member: MemberSummary? = nil
    /// A list: pictured by its first place's photo.
    var listID: UUID? = nil
    /// The colour faint behind the symbol in that colour, like the round action buttons; otherwise the symbol on grey.
    var tint: Color? = nil
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: Theme.Spacing.m) {
                if let member {
                    AvatarView(member: member, size: 48)
                } else if let place {
                    PlaceThumbnail(id: place.id.uuidString, path: nil, url: place.photoURL,
                                   coordinate: place.coordinate, symbol: place.iconName, size: 48)
                } else if let city {
                    CityThumbnail(destination: city, size: 48)
                } else if let listID {
                    ListCover(listID: listID)
                } else if let tint {
                    // Like the round action buttons: the colour faint behind, the symbol in the colour.
                    Image(systemName: symbol)
                        .font(.headline)
                        .foregroundStyle(tint)
                        .frame(width: 48, height: 48)
                        .background(tint.opacity(0.15), in: RoundedRectangle(cornerRadius: 12))
                        .accessibilityHidden(true)
                } else {
                    Image(systemName: symbol)
                        .font(.headline)
                        .frame(width: 48, height: 48)
                        .background(Roam.fill, in: RoundedRectangle(cornerRadius: 12))
                        .accessibilityHidden(true)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.headline).lineLimit(1)
                    if let subtitle, !subtitle.isEmpty {
                        Text(subtitle).font(.footnote).foregroundStyle(Roam.inkMuted).lineLimit(2)
                    }
                    if let note, !note.isEmpty {
                        Text(note).font(.footnote).foregroundStyle(Roam.inkMuted).lineLimit(2)
                    }
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.caption.weight(.semibold))
                    .foregroundStyle(Roam.inkMuted).accessibilityHidden(true)
            }
            .foregroundStyle(Roam.ink)
            .padding(.vertical, Theme.Spacing.s)
            .contentShape(Rectangle())
        }.tapID("receivedsharesview.chevron-right")
        .buttonStyle(.plain)
    }
}

struct ReceivedShareRow: View {
    let share: DirectShare
    @Environment(AppRouter.self) private var router

    var body: some View {
        // Who sent it, then their note on the line below.
        SocialNavigationRow(title: share.title, symbol: share.list != nil ? "list.bullet" : share.city != nil ? "building.2" : "airplane",
                            subtitle: "From \(share.sender.displayName)", note: share.message,
                            place: share.experience, city: share.city, listID: share.list?.id) {
            if let place = share.experience { router.push(.experience(place.id)) }
            else if let city = share.city { router.push(.city(city)) }
            else if let list = share.list { router.push(.list(list.id)) }
            else if let trip = share.trip { router.push(.trip(trip.id)) }
        }
        .accessibilityIdentifier("foryou-pick-open-\(share.title)")
    }
}

struct ReceivedSharesView: View {
    @Environment(AppServices.self) private var services
    @Environment(SessionStore.self) private var session
    @State private var phase: LoadPhase<[DirectShare]> = .idle

    var body: some View {
        ScrollView {
            Group {
                switch phase {
                case .idle, .loading: SkeletonList(rows: 3)
                case .failed(let error):
                    InlineRetryView(message: error) { Task { await load() } }
                case .loaded(let shares):
                    if shares.isEmpty {
                        EmptyStateView(systemImage: "paperplane", title: "Nothing sent yet",
                                       message: "Places and lists from friends will appear here.")
                    } else {
                        // The same cards as Sent to you on Discover: the photo, then who sent it and their note.
                        LazyVStack(spacing: Theme.Spacing.xl) {
                            ForEach(shares) { share in PickCard(share: share) }
                        }
                    }
                }
            }
            .padding(Theme.Spacing.l)
        }
        .contentMargins(.bottom, RoamTabBar.reservedHeight, for: .scrollContent)
        .background(Roam.paper)
        .navigationTitle("Sent to you")
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
        .refreshable { await load() }
        .screenIdentifier("received-shares")
    }

    private func load() async {
        if phase.value == nil { phase = .loading }
        do { phase = .loaded(try await services.plans.sharedWithMe()) }
        catch { phase = .failed(session.handle(error)) }
    }
}

/// A city as a row thumbnail: its Google photo (Wikipedia's when Google has none), else its map.
struct CityThumbnail: View {
    let destination: Destination
    var size: CGFloat = 48
    @Environment(AppServices.self) private var services
    @State private var photo: AreaPhotos.Photo?

    var body: some View {
        PlaceThumbnail(id: "city-\(destination.id)", url: photo?.url, coordinate: destination.coordinate, symbol: "building.2", size: size)
            .task(id: destination.id) {
                photo = await AreaPhotos.city(services, name: destination.name, region: destination.region,
                                              country: destination.countryName, coordinate: destination.coordinate)
            }
    }
}

/// A list's picture, picked automatically: the photo of the first place in it that has one (the list icon until then, or
/// when none do). Remembered while the app is open, so rows don't reload it.
struct ListCover: View {
    let listID: UUID
    var size: CGFloat = 48

    @Environment(AppServices.self) private var services
    @MainActor private static var covers: [UUID: ExperienceSummary?] = [:]
    @State private var cover: ExperienceSummary?

    var body: some View {
        Group {
            if let cover {
                PlaceThumbnail(id: cover.id.uuidString, url: cover.photoURL, coordinate: cover.coordinate, symbol: cover.iconName, size: size)
            } else {
                Image(systemName: "list.bullet")
                    .font(.headline)
                    .foregroundStyle(Roam.ink)
                    .frame(width: size, height: size)
                    .background(Roam.fill, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
        }
        .accessibilityHidden(true)
        .task(id: listID) {
            if let known = Self.covers[listID] { cover = known; return }
            guard let detail = try? await services.plans.list(id: listID) else { return }
            let items = detail.items.map(\.experience)
            let found = items.first { $0.photoURL != nil } ?? items.first
            Self.covers[listID] = found
            cover = found
        }
    }

    /// Forget a list's picture after its places change, so it's picked again.
    @MainActor static func forget(_ listID: UUID) { covers[listID] = nil }
}

/// Your wishlist's picture: the photo of a place you've saved.
struct WishlistCover: View {
    var size: CGFloat = 48

    @Environment(AppServices.self) private var services
    @Environment(SessionStore.self) private var session
    @State private var cover: ExperienceSummary?

    var body: some View {
        Group {
            if let cover {
                PlaceThumbnail(id: cover.id.uuidString, url: cover.photoURL, coordinate: cover.coordinate, symbol: cover.iconName, size: size)
            } else {
                Image(systemName: "bookmark.fill")
                    .font(.headline)
                    .foregroundStyle(.white)
                    .frame(width: size, height: size)
                    .background(PlaceState.wishlist.markerColor, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
        }
        .accessibilityHidden(true)
        .task {
            guard let me = session.userID, let saved = try? await services.lists.want(ownerID: me) else { return }
            let places = saved.map(\.experience)
            cover = places.first { $0.photoURL != nil } ?? places.first
        }
    }
}

/// Something a friend sent you (on Discover and on the Sent to you page), laid out like a log on the Friends tab: its
/// photo with its name and where it is across the top, and the friend's note set into the bottom in a speech bubble with
/// their picture and name.
struct PickCard: View {
    let share: DirectShare
    /// Shown in your conversation with them (their Shared page), where tapping a long message opens it out. Elsewhere,
    /// tapping the message opens that conversation at it.
    var inConversation = false

    @Environment(AppServices.self) private var services
    @Environment(SessionStore.self) private var session
    @Environment(AppRouter.self) private var router
    @State private var cover: (url: URL?, location: CLLocationCoordinate2D?)?
    /// A long note opened out to show all of it.
    @State private var expanded = false
    /// The note's height in full and as shown (one line until opened): tapping opens it when it doesn't all fit.
    @State private var fullHeight: CGFloat = 0
    @State private var shownHeight: CGFloat = 0
    @State private var lineWidth: CGFloat = 0

    var body: some View {
        // The photo, with its name and where it is across the top and the friend's note set into the bottom as a
        // speech bubble.
        Button(action: open) {
            // Square: as tall as it is wide.
            Color.clear
                .aspectRatio(1, contentMode: .fit)
                .overlay {
                    GeometryReader { size in
                        PlacePhotoView(url: cover?.url, label: "Photo of \(share.title)", placeholderSymbol: symbol, height: size.size.height,
                                       showsCredit: false, cornerRadius: 0, location: cover?.location, pending: cover == nil)
                    }
                }
                .overlay(alignment: .top) {
                    VStack(alignment: .leading, spacing: -3) {
                        Text(share.title).font(.roamTitle()).foregroundStyle(.white).lineLimit(1)
                        if !line.isEmpty {
                            Text(line).font(.subheadline).foregroundStyle(.white.opacity(0.85)).lineLimit(1)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(Theme.Spacing.l)
                    .padding(.bottom, Theme.Spacing.l)
                    .background(LinearGradient(colors: [.black.opacity(0.6), .clear], startPoint: .top, endPoint: .bottom))
                    .allowsHitTesting(false)
                }
                .overlay(alignment: .bottom) { note.padding(Theme.Spacing.s) }
                .clipShape(RoundedRectangle(cornerRadius: ActivityCardView.corner, style: .continuous))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .tapID("foryou-pick-open-\(share.title)")
        .task(id: share.id) { cover = await findCover() }
    }

    /// Their note like a text message: one frosted speech bubble holding their picture, their name and what they said.
    /// Your message bubble's light purple (a deeper violet in dark mode), solid so the photo doesn't muddy it.
    static let yourBubble = Color(uiColor: UIColor { $0.userInterfaceStyle == .dark
        ? UIColor(red: 0.24, green: 0.22, blue: 0.40, alpha: 1) : UIColor(red: 0.91, green: 0.90, blue: 0.99, alpha: 1) })

    /// Something you sent (on a friend's Shared page): your message, so the bubble faces the other way, like Messages.
    private var isMine: Bool { share.sender.id == session.userID }

    private var note: some View {
        let mine = isMine
        let picture = AvatarView(member: share.sender, size: 32)
            .highPriorityGesture(TapGesture().onEnded { openSender() })
            .accessibilityAddTraits(.isButton)
        let words = VStack(alignment: .leading, spacing: -2) {
            Text(mine ? "You" : share.sender.displayName).font(.subheadline.weight(.semibold)).foregroundStyle(Roam.ink)
                .highPriorityGesture(TapGesture().onEnded { openSender() })
                .accessibilityAddTraits(.isButton)
            Text(share.message.isEmpty ? (mine ? "You sent this" : "Sent you this") : (expanded ? share.message : wholeWords(share.message)))
                .font(.subheadline).foregroundStyle(share.message.isEmpty ? Roam.inkMuted : Roam.ink)
                .lineLimit(expanded ? nil : 1)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
                .onGeometryChange(for: CGSize.self) { $0.size } action: { shownHeight = $0.height; lineWidth = $0.width }
                // In your conversation with them, tapping opens a long message out (and back); elsewhere it opens that
                // conversation at this message.
                .contentShape(Rectangle())
                .highPriorityGesture(TapGesture().onEnded { tapMessage() })
                .accessibilityHint(inConversation ? (expanded ? "Shows less" : (fullHeight > shownHeight + 1 ? "Shows the whole message" : ""))
                                                  : "Opens your messages with them")
                // The same note laid out in full at the same width, unseen, to tell whether it's cut short.
                .background(alignment: .topLeading) {
                    Text(share.message).font(.subheadline)
                        .fixedSize(horizontal: false, vertical: true)
                        .hidden()
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { fullHeight = $0 }
                }
        }
        .commentLead(body: .subheadline, spacing: -2)
        // The same layout either way (picture on the left); only the bubble flips: yours has its tail at the bottom right.
        return HStack(alignment: .commentLead, spacing: Theme.Spacing.s) {
            picture
            words
        }
        .padding(.leading, mine ? 14 : MessageBubble.tail + 10)
        .padding(.trailing, mine ? MessageBubble.tail + 10 : 14)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity)
        // Theirs: frosted glass, so a little of the photo shows through. Yours: solid light purple, like the Shared row.
        .background {
            Group {
                if mine { MessageBubble().fill(Self.yourBubble) } else { MessageBubble().fill(.regularMaterial) }
            }
            .scaleEffect(x: mine ? -1 : 1)
        }
        // The bubble never leaves the page: only the picture and name (their profile) and the photo around it (what they
        // sent) go anywhere. A tap on the bubble's empty space does nothing.
        .contentShape(Rectangle())
        .onTapGesture { TapRecorder.named("foryou-pick-bubble") }
    }


    /// The note cut to the whole words that fit on one line, then "…" ("Get the…", never "Get the t…").
    private func wholeWords(_ text: String) -> String {
        let font = UIFont.preferredFont(forTextStyle: .subheadline)
        func width(_ string: String) -> CGFloat { (string as NSString).size(withAttributes: [.font: font]).width }
        guard lineWidth > 0, width(text) > lineWidth else { return text }
        var words = text.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
        while words.count > 1 {
            words.removeLast()
            let candidate = words.joined(separator: " ").trimmingCharacters(in: .punctuationCharacters) + "…"
            if width(candidate) <= lineWidth { return candidate }
        }
        return text
    }

    /// In the conversation, a long message opens out (and back); anywhere else, the message opens your conversation with
    /// them, scrolled to it, so the things you send each other read like a text thread.
    private func tapMessage() {
        if inConversation {
            guard expanded || fullHeight > shownHeight + 1 else { return }
            TapRecorder.named("foryou-pick-expand")
            withAnimation(.spring(duration: 0.3)) { expanded.toggle() }
        } else if share.sender.id != session.userID {
            TapRecorder.named("foryou-pick-conversation")
            router.push(.sharedBetween(share.sender.id, name: share.sender.displayName, focus: share.id))
        }
    }

    /// Their picture or name opens their profile; the rest of the card, message included, opens what they sent.
    private func openSender() {
        TapRecorder.named("foryou-pick-sender")
        router.push(.member(share.sender.id))
    }

    private var symbol: String {
        share.experience?.iconName ?? (share.city != nil ? "signpost.right.and.left" : share.list != nil ? "list.bullet" : "airplane")
    }

    /// Where it is (a place or city), how many places (a list), or when (a trip).
    private var line: String {
        if let place = share.experience { return place.areaLine }
        if let city = share.city { return city.subtitle }
        if let list = share.list { return list.itemCount == 1 ? "List · 1 place" : "List · \(list.itemCount) places" }
        if let trip = share.trip { return MyTimeline.range(trip.startDate, trip.endDate) ?? "" }
        return ""
    }

    /// The photo: the place's own; a city's Google photo; a list's first place with one; a trip's first city.
    private func findCover() async -> (url: URL?, location: CLLocationCoordinate2D?) {
        if let place = share.experience { return (place.photoURL, place.coordinate) }
        let city = share.city ?? share.trip?.coverCity
        if let city {
            let photo = await AreaPhotos.city(services, name: city.name, region: city.region, country: city.countryName, coordinate: city.coordinate)
            return (photo?.url, city.coordinate)
        }
        if let list = share.list, let detail = try? await services.plans.list(id: list.id) {
            let items = detail.items.map(\.experience)
            let first = items.first { $0.photoURL != nil } ?? items.first
            return (first?.photoURL, first?.coordinate)
        }
        return (nil, nil)
    }

    private func open() {
        if let place = share.experience { router.push(.experience(place.id)) }
        else if let city = share.city { router.push(.city(city)) }
        else if let list = share.list { router.push(.list(list.id)) }
        else if let trip = share.trip { router.push(.trip(trip.id)) }
    }
}

/// A text-message speech bubble, like Messages: one smooth outline whose tail curls out of the bottom-left corner,
/// towards the sender's picture. Content inside needs `tail` extra room on its leading side.
struct MessageBubble: Shape {
    /// How far in from the left edge the bubble's body starts (the tail fills the gap at the bottom).
    static let tail: CGFloat = 4

    func path(in rect: CGRect) -> Path {
        let w = rect.width, h = rect.height, t = Self.tail
        // Corner radius: a pill when it's one line, Messages' rounding when it's more.
        let r = min(18, (h - 2) / 2)
        let k: CGFloat = 0.45
        var p = Path()
        p.move(to: CGPoint(x: t + r + 1, y: h))
        p.addLine(to: CGPoint(x: w - r, y: h))
        p.addCurve(to: CGPoint(x: w, y: h - r), control1: CGPoint(x: w - r * k, y: h), control2: CGPoint(x: w, y: h - r * k))
        p.addLine(to: CGPoint(x: w, y: r))
        p.addCurve(to: CGPoint(x: w - r, y: 0), control1: CGPoint(x: w, y: r * k), control2: CGPoint(x: w - r * k, y: 0))
        p.addLine(to: CGPoint(x: t + r, y: 0))
        p.addCurve(to: CGPoint(x: t, y: r), control1: CGPoint(x: t + r * k, y: 0), control2: CGPoint(x: t, y: r * k))
        // Down the left side to the tail, which flicks out to the corner and curves back into the bottom edge.
        p.addLine(to: CGPoint(x: t, y: max(r, h - 11)))
        p.addCurve(to: CGPoint(x: 0, y: h), control1: CGPoint(x: t, y: h - 1), control2: CGPoint(x: 0, y: h))
        p.addCurve(to: CGPoint(x: t + 7, y: h - 4), control1: CGPoint(x: 4, y: h + 0.5), control2: CGPoint(x: t + 4, y: h - 1))
        p.addCurve(to: CGPoint(x: t + r + 1, y: h), control1: CGPoint(x: t + 12, y: h), control2: CGPoint(x: t + r - 2, y: h))
        p.closeSubpath()
        return p.offsetBy(dx: rect.minX, dy: rect.minY)
    }
}

/// Everything you and a friend have sent each other, newest first, from their profile: the same cards as Sent to you,
/// each with whoever sent it in its bubble.
struct SharedBetweenView: View {
    let friendID: UUID
    let name: String
    /// A message to open at (tapped on Discover or Sent to you).
    var focus: UUID? = nil

    @Environment(AppServices.self) private var services
    @Environment(SessionStore.self) private var session
    @State private var phase: LoadPhase<[DirectShare]> = .idle

    var body: some View {
        ScrollViewReader { reader in
            ScrollView {
                Group {
                    switch phase {
                    case .idle, .loading: SkeletonList(rows: 3)
                    case .failed(let error): InlineRetryView(message: error) { Task { await load() } }
                    case .loaded(let shares):
                        if shares.isEmpty {
                            EmptyStateView(systemImage: "paperplane", title: "Nothing shared yet",
                                           message: "Places, lists and trips you and \(name) send each other appear here.")
                        } else {
                            // Like a text thread: oldest at the top, the newest at the bottom.
                            LazyVStack(spacing: Theme.Spacing.xl) {
                                ForEach(shares) { share in PickCard(share: share, inConversation: true).id(share.id) }
                            }
                        }
                    }
                }
                .padding(Theme.Spacing.l)
            }
            .defaultScrollAnchor(.bottom)
            .onChange(of: phase.value?.count) { _, _ in
                // Opened from a message: straight to it; otherwise the newest, at the bottom, as in Messages.
                guard let shares = phase.value, let target = focus ?? shares.last?.id else { return }
                Task { @MainActor in reader.scrollTo(target, anchor: focus == nil ? .bottom : .center) }
            }
        }
        .contentMargins(.bottom, RoamTabBar.reservedHeight, for: .scrollContent)
        .background(Roam.paper)
        .navigationTitle("You and \(name)")
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
        .refreshable { await load() }
        .screenIdentifier("shared-between")
    }

    private func load() async {
        if phase.value == nil { phase = .loading }
        do { phase = .loaded(Array(try await services.plans.sharedBetween(otherID: friendID).reversed())) }
        catch { if phase.value == nil { phase = .failed(session.handle(error)) } }
    }
}
