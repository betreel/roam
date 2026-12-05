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
                        // The same cards as Picked for you on Discover: the photo, then who sent it and their note.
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

/// Something a friend sent you (Picked for you on Discover, and Sent to you): its photo card (a place, city, list or trip), then the friend's picture and
/// name with their note under it, like a comment.
struct PickCard: View {
    let share: DirectShare

    @Environment(AppRouter.self) private var router

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.m) {
            Button(action: open) { photo }
                .buttonStyle(.plain)
                .tapID("foryou-pick-open-\(share.title)")
            HStack(alignment: .top, spacing: Theme.Spacing.s) {
                AvatarView(member: share.sender, size: 32)
                VStack(alignment: .leading, spacing: 1) {
                    Text(share.sender.displayName).font(.subheadline.weight(.semibold)).foregroundStyle(Roam.ink)
                    Text(share.message.isEmpty ? "Sent you this" : share.message)
                        .font(.subheadline).foregroundStyle(share.message.isEmpty ? Roam.inkMuted : Roam.ink)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, Theme.Spacing.xs)
            .contentShape(Rectangle())
            .onTapGesture { TapRecorder.named("foryou-pick-sender"); router.push(.member(share.sender.id)) }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isButton)
        }
    }

    @ViewBuilder private var photo: some View {
        if let place = share.experience {
            HeroPhotoCard(url: place.photoURL, title: place.name,
                          subtitle: [place.locality, place.countryName].compactMap { $0 }.joined(separator: ", "),
                          symbol: place.iconName, location: place.coordinate)
        } else if let city = share.city {
            CityHeroCard(city: city)
        } else if let list = share.list {
            ListHeroCard(list: list)
        } else if let trip = share.trip {
            if let city = trip.coverCity {
                CityHeroCard(city: city, subtitle: trip.name)
            } else {
                HeroPhotoCard(title: trip.name, subtitle: MyTimeline.range(trip.startDate, trip.endDate) ?? "", symbol: "airplane")
            }
        }
    }

    private func open() {
        if let place = share.experience { router.push(.experience(place.id)) }
        else if let city = share.city { router.push(.city(city)) }
        else if let list = share.list { router.push(.list(list.id)) }
        else if let trip = share.trip { router.push(.trip(trip.id)) }
    }
}

/// A list as a big card, led by the photo of its first place that has one.
struct ListHeroCard: View {
    let list: PlaceList

    @Environment(AppServices.self) private var services
    @State private var cover: ExperienceSummary?

    var body: some View {
        HeroPhotoCard(url: cover?.photoURL, title: list.title,
                      subtitle: list.itemCount == 1 ? "List · 1 place" : "List · \(list.itemCount) places",
                      symbol: "list.bullet", location: cover?.coordinate)
            .task(id: list.id) {
                guard let detail = try? await services.plans.list(id: list.id) else { return }
                let items = detail.items.map(\.experience)
                cover = items.first { $0.photoURL != nil } ?? items.first
            }
    }
}
