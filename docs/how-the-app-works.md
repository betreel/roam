# How the app works

How Roam's data model, backend and code fit together. For every screen and what each tap does, see [screens.md](screens.md); for how screens look, [design-language.md](design-language.md).

## Model

- **Place → city → state → country.** Grouping is automatic from a place's address.
  - Mountains and lakes without a town take their municipality as their city.
  - Countries, states and towns are never place results.
- **States:**
  - **Been:** a logged visit, a logged city or a home.
  - **Going:** on an upcoming trip.
  - **Saved:** wishlisted. Places, cities, states and whole countries can all be saved.
- **Been beats wishlist** at every level. Being somewhere removes it from your wishlist (database triggers in
  `20261105001200_been_beats_wishlist`). Saving a place also puts its city and country on your wishlist until you've
  been.
- **Planning is by city:** trips hold cities (or whole countries). Places are saved, and a trip shows what you've saved
  in its cities. Trip status comes from its dates.
- **Homes:** one or more home cities. A home counts as been. When logging, "Part of" defaults to a trip happening now
  near the place, otherwise to Home.
- **Logging:**
  - A visit has a feeling (Didn't like, Neutral or Liked it; new logs start at Neutral), an optional date, a trip or
    home, photos (no limit), a note and an audience (Only me, Friends or Public; Public is the default).
  - Ranking uses comparisons, and the score is stored out of 10.
  - Saving or unsaving a place offline shows straight away and waits on the phone (`LibraryStore.queued`, account
    storage, latest tap per place wins); it's sent when the connection is back, and fresh library snapshots keep it on
    top until then. Cities and countries still need the connection to save.
  - Offline, a new log or visit is kept on the phone (`OfflineLogs`, account storage) and sent unranked, with the same
    operation ID, as soon as the connection is back; new photos wait in their photo draft and upload first. A log saved
    with a feeling then shows on Profile to rank: just the comparisons, saved as a first ranking with no visit, which
    joins the place's latest visit (`20261207000200_rank_a_logged_place`).
  - Cities can be logged too, with the places you went there.
  - Countries and states ask "Where in Norway?".
- **Friends** are two-way friend requests. Any name or picture opens that person's profile: their globe with a card of
  who they are, their friends, passport and shared lists, homes and activity. Your own profile is the Profile tab.
- **Scores** are hidden app-wide (`Score.isShown == false`), except friends' stars and your own on a place page, shown
  out of 5. Google's rating is shown separately as `★ 4.6 (1.2K)`.
- **Photos:** your own photos come first. After that, a place uses Google, then a map with a pin. Cities, states and
  countries use Google's photo, cached and retried daily when missing, then Wikipedia.
  - On the phone: uploaded photos are kept in the app's Caches folder (up to 250 MB, longest-unviewed first out; kept across
    launches and wiped on sign-out or a different account); Google's for as long as their headers allow (a day), through
    `URLCache`; city and country photo links for three days. Pictures ready to draw are held in memory up to 100 MB
    (uploaded) and 80 MB (web), by unpacked size (`ImageMemoryCache`). Profile pictures and list thumbnails are unpacked
    at their shown size (rounded up to 128/256/512 px, so never soft) and kept apart, 20 MB each (`SmallImage`). The Friends feed and Discover
    download photos ahead of scrolling, and an expired Google link fetches a fresh one (`google-place` with `photoURL`).
    City, state and country photo lookups made within 40 ms of each other go to `google-place` as one request
    (`areas`, up to 40; `AreaPhotoBatcher`), falling back to one each against an older server.
  - Opening the app: your profile and Discover's last suggestions are kept on the phone (account storage, wiped on
    sign-out), so the app opens on them while fresh copies load behind; offline it stays open on them. Discover loads
    first, and the Friends and Profile tabs wait for it (at most 3 s) unless they're the open tab (`LaunchOrder`). The
    Friends feed's first page and your places (Profile) are kept the same way. The feed loads once per app open and isn't
    reloaded on switching tabs: only on pull to refresh, after your own changes, or coming back after 10+ minutes.
  - Keeping the app smooth as it opens: only the open tab is built straight away. The others are built one at a time
    behind it (`MainTabView.buildOtherTabs`): Friends once Discover has loaded, Profile once Friends has, and Profile's
    globe a moment after its tab. A tab you open first is built at once. Saved copies are written, and read for tabs out
    of sight, off the main thread (`AccountStorage.writeInBackground` / `readInBackground`), photos are unpacked off it
    (`SmallImage.unpack`), and a profile's activity cards are built only as they scroll into view.
  - Offline: `ConnectionMonitor` watches the system's network path. While it's down a no-wifi circle shows at the top
    right of every page, and when it's back any Try again card on screen reloads itself. A page with nothing to show
    says "Not available offline"; extras that can't load (friends who've been, suggestions, a refresh of what's already
    showing, Load more) show nothing (`InlineRetryView(hidesWhenOffline:)`).
    Trips open offline: the Trips list and each trip from the copy saved with your places (`MyPlacesSnapshot`), and
    any trip you've opened online, a friend's too, with its visits (`OfflineTrip`, up to 200). City and country pages
    keep their friends and suggestions as they last loaded (`OfflineArea`, up to 300), and your own places, saves,
    homes and dates on them come from the saved copy.
    Place pages open offline: every page opened online is kept, and the offline pack (`OfflinePack`) keeps the places
    on upcoming and current trips, your wishlist and places, the Friends feed and Sent to you, one file each in
    account storage (`OfflinePlaces`, up to 1,500, oldest out; wiped on sign-out). It reads the lists the app already
    saved and fetches their pages 100 at a time (`experience_details`): on Wi-Fi at most every 6 hours, and only
    trip places on mobile data, at most hourly. It never fetches Google photos or ratings.
    Offline there are no maps: place, city and profile pages (yours and friends'), and a list's map, open as a plain
    full-screen page instead of a card over a map, like a country's page (`GlobeSheetLayout(locksFull:)`); a city's has no
    search bar. A card's small map, for a place with no photo, shows the place's icon on a plain tile instead.
  - Wikipedia blurbs are kept on the phone for a month (a page with no article for three days), in
    `Caches/wikipedia-guides.json`; Discover looks up its first ten cities' blurbs ahead of time.
- **Set aside, not deleted:** a friend's travel profile, "new this year" and your shared wishlist. The code is all
  here, with nothing opening it.
- **Removed:** the Explore tab.

## Backend

Migrations from `20261101…` on in `supabase/migrations/` are each named for what they add:

- **Friendships and audience:** `friendships`, `audience_trips_lists_shares_taste`, `friend_memories`
- **Homes, trips and cities:**
  - `home_cities_trip_cities`, `home_marks_visited`, `trip_countries`, `trip_places_to_saved`
  - `set_visit_trip` (change a visit's trip; it must be yours)
- **Passport and been:**
  - `passport`, `visited_city_dates`, `passport_marked_dates`, `city_logs`, `city_log_photos`
  - `been_beats_wishlist` (triggers that clear wishlists of anywhere you've been)
- **Wishlists:** `saved_cities`, `saved_countries`, `saved_regions*`
- **Photos:** `google_place_details`, `country_photos`, `area_photos`, `photo_misses_retry_daily`, `my_photos`,
  `no_photo_limit`
- **Friends tab:** `friends_feed()` returns friends' dated visits you may see; the app groups them per friend and city
  (`Roam/Domain/FriendFeed.swift`).
- **Suggestions:** `suggested_places()`, `suggested_cities()`, `hide_suggestion()` and `onboarding_places()`
  (`20261107000100_suggestions`). Weights and rules are in [decisions.md](decisions.md), "Suggestions".
- **Edge function:** `supabase/functions/google-place` looks up Google photos and ratings near a place, refreshed about
  weekly.

## Key files

| Area | File |
|---|---|
| Tokens, cards, buttons | `Roam/DesignSystem/Theme.swift`, `RoamMarks.swift`, `PlaceMapMarkers.swift` |
| Tab bar, routes | `Roam/App/MainTabView.swift`, `Roam/App/AppRouter.swift` |
| Swipe-up card | `Roam/DesignSystem/GlobeSheetLayout.swift` |
| Standard rows, date row | `Roam/Features/Lists/MyPlacesSections.swift` |
| Photo cards, home and trip cards, Trips and Wishlist pages | `Roam/Features/Lists/MyPlacesTabs.swift` |
| Profile tab and anyone's profile (globe and card) | `Roam/Features/Profile/ProfileRootView.swift` |
| Passport | `Roam/Features/Lists/MyPlacesSections.swift` (`PassportView`) |
| Globe outlines (countries, regions, landmasses) | `Roam/Geography/CountryGeometry.swift`, `Roam/Resources/Geo/` (Natural Earth, public domain) |
| Photos, gallery, Wikipedia | `Roam/Places/PlaceBackground.swift` |
| Discover / city / country | `Roam/Features/ForYou/` |
| Suggestions: reason lines, order, taste lean | `Roam/Domain/Suggestions.swift` |
| Onboarding (where have you been, rank them) | `Roam/Features/Onboarding/` |
| Place page | `Roam/Features/Experience/ExperienceDetailView.swift`, `MyVisitsCard.swift` |
| Friends on a place | `Roam/Features/Memories/PublicMemoriesSection.swift` |
| Friends tab | `Roam/Features/Feed/FeedRootView.swift`, `Roam/Domain/FriendFeed.swift` |
| Log screen | `Roam/Features/Rating/RatingFlowView.swift`, `RatingFlowModel.swift` |
| Trips | `Roam/Features/Plans/TripViews.swift` |
| Search | `Roam/Features/Search/PlaceSearchResults.swift` |

## Not done yet

- The tests are behind the current app: the Xcode test targets don't compile
  ([#94](https://github.com/betreel/roam/issues/94)), and most database tests stop early on removed functions
  ([#130](https://github.com/betreel/roam/issues/130)).
- Daniel built Roam's social side: friendships, posts, comments, likes, finding people, sharing and profiles. Comments,
  likes, lists, sending and friend profiles are back in the current design. A good way to make posts and searching for
  friends from Discover are still to come.
- The fixture backend only stubs the newer features.
- iOS 18 still needs a runtime check (Liquid Glass falls back to frosted material before iOS 26).
- Google's terms require its photo credit and limit how long its data is kept. We refresh about weekly.
