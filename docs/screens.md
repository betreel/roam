# Roam screens

Every screen people can reach: what's on it, what each tap does, and how you move between screens. Keep this current
when you change a screen. `docs/design-language.md` covers how they look.

## Opening Roam

- **Loading screen:** "Roam" and a spinner. Once signed in, it stays up over Discover until Discover's suggestions and
  the photos on its first screen have loaded, so the page is ready when it goes (photos already on the phone show at
  once). It never stays more than 3 seconds after the app is ready behind it; then Discover shows with plain tiles
  filling in. Opening on My Places after setup lifts it straight away.

## Signing in

- **Welcome:** the Roam logo (the app icon, as big as the screen allows), "Roam", and "Find places you love from people
  you trust." Continue with Apple (black; new and returning
  people both use it) and Sign in with email (grey; for accounts with a password) sit at the bottom. Under them, a grey
  footnote: "By continuing, you agree to Roam's Terms of Use and Privacy Policy", each a link to the published page.
- **Sign in, and the email steps** (create account, code, forgot password, new password): the round glass back button,
  a big title (no line under it), grey rounded fields, quiet links under them, and the black action pinned at the bottom.
- **Setup** (a new account), one page per step (just a title, no line under it) with a round back button and a thin
  progress bar at the top, and the
  step's button pinned at the bottom (grey "Skip for now" when nothing's chosen, black "Continue" once something is):
  1. **What's your name?**, then **your handle** (a tick once it's free). These make the profile. When Apple shared
     their name on first sign-in, setup opens on the handle (suggested from it); back still edits the name.
  2. **A profile photo**: tap the big circle to choose one.
  3. **What do you like?** Five questions (atmosphere, budget, crowds, classics or hidden gems, pace), each a slider
     like the log screen's feeling: drag or tap to choose, tap the chosen one again to clear. These feed Plan with AI and can be changed in Settings.
  4. **Where's home?** Search cities and pick as many as you like; each shows as a row with × to take it off, and the
     search stays to add another. They become your home cities.
  5. **Add friends:** suggestions, or search for anyone, each with Add. "Start using Roam" finishes.
  Every step can go back. Nothing is saved until you continue from home: then the profile is made (name, handle,
  photo, preferences, homes) but nobody can find it yet. The people you add are only asked, and the profile only becomes
  findable, when you tap "Start using Roam". Setup never logs places.

## Everywhere

- **Keyboard:** scrolling any page or list puts it away; on a log, tapping anywhere off the note does too.

- **Tab bar:** Roam's own floating glass bar with Discover, Friends and Profile. Tapping a tab always goes back to its
  home page, scrolled to the top. On screens with a full-screen map (city, place, Profile), the bar steps aside until
  the card is fully up.
- **Offline:** while the phone has no connection, a glass circle with a crossed-out wifi symbol sits at the top right of
  every page, just left of the bug button, matching the buttons beside it. Nothing to tap. When the connection
  comes back it goes, and any "Try again" card on screen reloads by itself (not ones that would redo a change, like a
  failed delete).
  - Place pages open offline for places on your trips, wishlist and places, the Friends feed and Sent to you, and any
    place opened before. A friend's post opens as the Friends feed last showed it. Something that can't load offline
    shows a quiet grey "Not available offline" line instead of an error card. Screens that already have something keep
    it.
  - Save on a place works offline: it fills in straight away and goes when the connection is back (saving and unsaving
    offline sends only the last one). Saving a city or country still needs the connection.
  - Offline there are no maps: place, city and profile pages (friends' too) and a list's map open as a plain
    full-screen page, like a country's, with no search bar on a city. The map comes back with the connection.
- **Profile:** your profile and Settings are on the Profile tab; there's no picture at the top of the other tabs.
- **Bug button (TestFlight only):** a red circle with a bug is the right-most button at the top of every page. That
  covers the tab pages, everything pushed on them, welcome, sign-in and setup. App Store builds don't have it (it's
  `BuildChannel.isTestBuild`: TestFlight and Xcode builds), and Settings › Privacy and Support only mention it there. It snaps the screen, then opens **Report a bug**
  (its title top left, level with the ×):
  - What went wrong, in a note card.
  - The screenshot of the screen you were on, the full width of the page, with × to remove it. More appear under it.
  - An **Add another** row with a photos icon, for more screenshots or recordings from Photos (up to six). With none
    attached it says **Add screenshots or recordings**.
  - A grey footnote under them: reports are posted publicly on Roam's GitHub page, without your name or email, but
    screenshots show as they are.
  - **Send**, at the bottom.

  Signed out, it's words only. The report is saved with the steps that led to it (see `docs/telemetry.md`).
- **Swipe-up cards** (city, place, Profile) have three heights:
  - **Peek:** a short bubble.
  - **Half.**
  - **Full**, which shows the tab bar.

  Tapping the card's header swaps between half and full. Scrolling up raises the card; pulling down at the top lowers
  it.
- **Back:** a back button at the top left of pushed pages. Opening a place or city from another map stays on the same
  map (see City page), so there's no slide.
- **Search:** there are exactly three, and every search field is one of them (`RoamSearchField`).
  1. **Worldwide places** (Discover, Log a place, onboarding, city pickers, adding to a list): your own places, countries
     and states, then places and towns in the order Apple Maps' search box gives them: near you first, famous places
     anywhere still found ("Eiffel Tower" from Waterloo is Paris's). Apple's suggestions come first, then the rest of
     what its full search finds, each place once. Each place shows its town and country; two with the same name (two
     Coffee Cultures in Kitchener) show their street and town instead, so they're told apart. A town far from you shows only when Apple ranks it near the top or
     its whole name is typed, so "coffee" doesn't offer Coffee Springs, Alabama. No filters. A city picker keeps only the cities; Log a place leaves
     out countries and states; onboarding keeps only places.
  2. **A city or area** (city page, Add places when logging a city, "Where in Norway?"): only cities near it and places in
     or around it.
  3. **Accounts** (Find people, and picking friends for Send, trip invites and "went with", which lists only your
     friends).
  - Results look the same everywhere. Tapping one opens it, unless the screen is picking something.
  - The field's own × ends the search, and leaving the tab clears it. On Discover, tapping anywhere but a result ends it
    too.

## Discover

- **Top:** a "Search for places" bar. Scrolling down swaps them for a dark fade with "Discover" centred;
  scrolling back up brings them back.
- **Body:** "Places we think you'd enjoy", big city photo cards (grey placeholder cards while loading), ranked by Roam
  (see [decisions.md](decisions.md), "Suggestions").
  - Under each name: the country, then why it's suggested, such as "Portugal · Theo sent you a place here", "On your
    Japan trip", "On Maya's Lisbon list", "Maya loved it here", "Maya has been" or "Popular on Roam".
  - Your homes, cities you've been to and cities you've hidden never show.
  - A card opens that city's page. Long-press: Not interested hides it.
  - With nothing to suggest (no friends, nothing rated): "Nothing to suggest yet", "Add friends to see the places they love." and Find people.
  - **Sent to you** shows above the cards when friends have sent you something (the latest three): each is a square photo with
    its name and where it is across the top, and the friend's note set into the bottom in a speech bubble (with a tail,
    like Messages) holding their picture, name and what they said. The whole note always
    shows, even if it covers more of the photo. The friend's picture or name opens their profile; tapping the message opens your conversation with them (their Shared page) at that message; the photo
    around it opens the place, city, list or trip. The Sent to you
    page on your profile shows them all the same way.

## Friends

- **Top:** a "Search for friends" bar that slides Add friends up over the tab (× closes it) with its search ready to type,
  then a small white "+ Log" pill that
  opens Log a place (a search; pick a place to log a visit).
  Notifications are off for now. Scrolling down swaps the row for a dark fade with "Friends" centred; scrolling back up
  brings it back as glass on the fade.
- One card per dated friend log, newest first. A log is a visit; there are no separate posts. Only logs the log's
  audience allows show (Only me never does), with the log's own note and photos.
- Friends who went somewhere together (logs of the same place where one tagged the other with "With") show as one card
  with all their photos; the note, likes and comments are the newest log's.
- The top of a log, like Instagram: with no one else, "picture, name · date". With others (friends who logged it too, or
  anyone tagged with "With"), the pictures stacked with the author's on top, "Daniel Larkin with Nihal Menon" or "Daniel
  Larkin with 2 others", and the date on the line below. Each picture and name opens that person's profile; "2 others"
  opens a small white card in the middle of the screen listing everyone (tap outside to close), each opening their profile. There's no separate "With…" line.
- Logs sit straight on the page, with no card around them; the photos set them apart. Each log: a photo, either theirs (square; swipe between several, with dots at the bottom) or, with none, the
  place's Google photo at its usual size. Set into the top of the photo is one small line: their picture, name · date,
  which opens their profile (with no photo at all, the line sits on its own). Tapping a photo opens the log's own page; double-tapping likes it. Under the photo, a slim card with the place's name, city and country opens the place (with no photo, it's the standard place row instead). The note's first line (with "…" if there's more) sits bottom left in the photo, level with like and comment in white on the bottom right, on a dark fade (under the card when there's no photo); comment opens the log as its own page (the log, then the author's note as the first comment, then the comments as plain rows (each picture centred on the
name and first line), with no "Comments" heading, long-press to delete yours or report someone else's, and a round field pinned at the bottom with a send arrow). Double-tapping a photo likes it. A card never opens a page of its own.
- Likes and comments belong to the log. The comment field stays above the keyboard, and retry keeps the draft. A log is
  deleted from its place page; a tagged friend can remove their own tag.

## Add friends

- A back button and a white "Search for friends" bar at the top.
- Before you search: your friend requests, each with Accept (there's no separate requests page), then **Friends**, everyone
  you're friends with. Each name opens that person's profile. This is also where Friends on your own profile goes.
- Search results show everyone by name or @handle, each with its own Add, Requested, Accept or Friends button, so
  nothing takes two taps. Tapping a name opens that person's profile.

## Profile

The third tab (it was My Places). There's no profile picture at the top of the tabs any more: your profile is this tab.
Anyone else's profile opens the same way from their name.

A full-screen satellite globe of the person's places (been, then going on your own, then saved), with a swipe-up card
over it. It opens facing their places; with none yet (someone new), it faces their home city. Places shade their state, province or territory green, blue or yellow (the UK by its four nations; France, Spain, Italy,
Slovenia, Latvia, the Philippines and Azerbaijan by their bigger regions), each with its own border, from far out down to
about city level; a country too small to have regions in the outlines shades as a whole. Each landmass
shades on its own, so every island needs a place of its own (Oslo shades mainland Norway, not Svalbard). A whole
country saved shades all of it, every island included (just one region for a saved state), unless a place there
already shades a piece green or blue.

- **Opens halfway.** Swiped all the way down, your own card goes away and the tab bar shows over the globe; tapping
  Profile in the tab bar, or swiping up on the tab bar, brings the card back halfway. Someone else's does the same: swiped all the way down, the tab you
  opened them from (such as Friends) shows, and swiping up on it brings the card back.
- **Top bar:** on your own, back to Discover and recentre on the left in one glass pill as tall as the offline circle, with the card halfway or lowered all the way (fully up, the tab bar is there instead). On someone else's, back and recentre, and More
  (Mute or Unmute, Block, Report) on the right.
- **Header:** their picture, name and @handle. On your own, a round settings cog (filled like the card of rows under it) sits at the right edge and opens
  Settings (Edit profile is its first row); on anyone else's, their friendship button sits there (Add, Requested or Accept; once you're friends, a round
  checkmark that asks before removing them). Muted shows after their handle.
- **Bio**, when there is one.
- **Logged offline** (your own, only while there are any): each log saved with no connection, as the standard row.
  Waiting ones say "Uploads when you're back online" with a no-wifi mark; once sent, one saved with a
  feeling says "Logged" with a green Rank bubble (greyed out while offline, since ranking needs your list from the server), which opens straight into the comparisons (the feeling
  it was logged with is kept) and adds the ranking to that visit. One the server turned down says why, with Remove.
  Tapping a row opens the place.
- **A card of rows**, each with its icon in the colour of the round buttons:
  - **Friends:** on your own, Add friends (requests, then your friends); on someone else's, a plain list of their friends (not including you).
  - **Lists** on your own (your Wishlist first, then your lists). On someone else's, Lists opens the lists they've shared
    with you ("No lists yet" when there are none).
  - **Passport:** opens their passport (see below). Anyone's opens; it counts only logs whose audience includes you.
  - On your own: **Trips** (see below) and **Sent to you**. On a friend's: **Trips** (all the trips they own or have joined; trips aren't private among friends, and
    open read-only unless you're on them) and
    **Shared** (everything you've sent each other, like a text thread: oldest at the top, newest at the bottom,
    opening at the bottom or at the message you tapped; what you sent shows as your
    message: a blue-violet tinted glass bubble with white words with its tail and your picture on the right, the words still from the left).
- **Home cities** (rows with a black house), under the rows. Each opens its city page. Long-press one of your own to
  remove it.
- **Activity:** their logs that you can see, newest first, as on the Friends tab.

## Passport

- "17 countries · 27 cities", then one card per country, laid out like a trip to several countries: the country's photo on
  top (opening its page), then the cities been to there as rows under it, homes first, each with how many places.
- A city opens its city page; on someone else's passport, with their spots. Cities marked as been without a log show to
  friends only.
- On your own, **Add a city you've been to** at the bottom.

## Trips

- Your trip invitations first, when there are any, each with Accept and ×.
- **Upcoming:** your trips ahead, soonest first (rows with a blue plane), then a full-width "+ New trip".
- **Past:** trips you've been on, newest first (rows with a green mark).
- Both include trips you own and trips you've joined. Each row opens its trip page.

## Wishlist

The first row on Lists. The countries you've saved places, cities, states or the whole of, as photo cards (a two-across
grid from ten). Each opens its country page.

## City page

The app's explorer, used from every tab. Map buttons elsewhere open one, either the city you're in or the main city of
the country in view.

- **Map:** only your places, as green been and yellow saved pins using the place's icon. Suggestions stay in the card.
  - Tapping a pin opens that place in the card. The map doesn't move.
  - Tapping anything Apple shows on the map opens it as a place.
  - Tapping another city on the map opens that city's page on the same view.
- **Peek:** "Search <city>" in the tab bar's spot, with a blue directions circle beside it that asks Apple Maps or
  Google Maps. Searching stays within the city and its surroundings.
- **Opened:**
  - **Name:** the name, with its country under it.
  - **Round buttons:**
    - **Log** (green): ticks straight away and shows Start → End dates under the buttons. The visit saves once both
      dates are picked or you leave. Once you've been, the dates you gave show there.
    - **Wishlist** (yellow): saves the city. It greys out once you've been.
    - **Trip** (blue): add the city to an upcoming trip or start a new one.
    - **Send:** send the city to one or more friends, with an optional note. It shows in their Sent to you, with the
      city's photo, and opens its city page.
    - **Plan** (pink): opens the Plan with AI sheet (ChatGPT, Claude or copy).
    - **Home**, last: makes it one of your homes.
  - A home city has no round buttons: a solid house (tap to remove it as home) and Plan sit beside the name.
  - **Below the buttons:** the city's photo and Wikipedia blurb, then an untitled card of the places there you've saved,
    then one of the places you've been. Rows open the place.
  - **Friends who’ve been** shows friends with shared visits in the city. Tapping a friend opens their profile. The city map keeps showing your own pins.
  - **Suggestions:** big place photo cards, ranked by Roam, each with its reason line ("Theo sent you this", "On
    Maya's Lisbon list", "Maya and Theo loved it", "Maya has been", "Like the cafés you loved", "Like places you loved",
    "Popular on Roam"; the
    category when there's none) and the Google stars. Places you've been to, saved or hidden never show. A card opens
    the place. Long-press: Not interested hides it.
- **Opening a place from here** stays on this map. The map glides to it and the card swaps to the place, halfway up.
  Back brings the city's card back.

## Country and state pages

- **Header:** the name with its flag under it, and round buttons Been, Wishlist, Trip and Plan.
  - **Been** and **Wishlist** follow from your cities and places there. Removing Been asks first, then clears what you
    logged there (homes stay).
  - **Trip** opens a new trip with the country on it.
  - If the name won't fit beside the buttons, the buttons move under it.
- **Body:**
  - A Google photo and the Wikipedia blurb.
  - Your home there, which opens its city.
  - Your trips there (rows), which open the trip.
  - An untitled wishlist card, then a been card, of city rows that open the city.
  - Saved states, which open their state page.
  - Suggested cities as photo cards, ranked by Roam, each with its reason line (or the state when there's none).
    A card opens the city. Long-press: Not interested hides it.
- A state page also has a chip that opens its country.
- **Friends who’ve been** shows the cities friends visited in the country or state. Tapping a friend opens their profile. Suggested city cards use the same short reason line as Discover.

## Place page

A map with the place's pin and a swipe-up card. Look Around (binoculars) sits in the top bar beside back when
available (not with the card fully up), and tapping another place or pin swaps the card to it.

- **Header:**
  - The name, a grey city chip that opens the city, and Google's rating `★ 4.6 (1.2K)`.
  - The blue directions circle, which asks Apple Maps or Google Maps.
  - **Log / Been:** Log opens the log sheet. Once you've been, the button shows Been, and tapping it offers only
    Delete, with one confirmation, which removes your visits and ranking.
  - **Save:** saves or unsaves the place. It's greyed out once you've been.
  - **Send:** choose one or more friends and add an optional note (tap off it to put the keyboard away); each friend gets it. Friends can open it from Sent to you on their profile or
    from Discover. The place page shows who sent it and their note.
- **Card:**
  - **Photos:** a swipeable gallery with dots, your own photos first. The Wikipedia blurb sits under it when there is
    one.
  - **Your visits:** rows showing the first photo, the date and the first line of the note.
    - Tapping a row opens the log sheet filled in, to edit it.
    - Swiping a row left deletes it.
    - "+ Add visit" logs another visit. A log can link to an editable trip and tag current friends under With.
      A tag appears immediately to eligible viewers. Each friend logs their own visit.
    - New logs start with Friends. Public is visible to signed-in Roam members. Editing a log keeps its saved
      audience unless you change it.
  - **People who've been:** a titleless card. "You" comes first with your stars, then each friend with when they last
    went and their stars, with no chevron. Tapping a friend opens their profile. Long-pressing a friend offers Report.
  - Only you and your friends show. Visits from people you aren't friends with aren't listed.

## Trip page

- **Header:**
  - The name with an edit icon, which opens a sheet to rename the trip.
  - Start → End date bubbles, edited right there.
  - The owner can delete the trip and manage invitations from the People card. Invitees accept or decline at the top of Trips
    on their profile. Accepted members can edit the itinerary and dates, log their own visits, and leave.
- **People:** the owner, then each member. The owner swipes a member left for a small red pill with a person-and-×
  icon, which takes them off the trip (or cancels their invitation) straight away. The owner's own row doesn't swipe.
  Across the bottom of the card is a full-width bubble: an orange **Invite a friend** for the owner, or a red
  **Leave trip** for a member, which asks once before you leave. Invite a friend opens Invite to trip: tick as many
  friends as you like (people already on the trip aren't listed), then Invite, which is off until someone's ticked.
- **Places:**
  - **One country:** each city as a big photo card that opens the city.
  - **Several countries:** one card per country, with the country's photo on top (opens the country) and its cities as
    rows (each opens the city).
  - Swiping a city or country deletes it from the trip.
- **Visits:** Scroll below the itinerary to see the places logged on the trip, with who went and when. Tap a row to
  open its activity, or the place if it has no activity. This section appears once there's a visit you can see.
- **Add to trip:** opens the city search. A trip with no cities yet shows just this button, with no other prompt.
- **Offline:** any trip you've opened online opens as it last loaded, Visits included; your own trips open even if you never have.

## Lists and Sent to you

- **Lists** (Profile › Lists): Wishlist first, then your lists as standard rows (a picture, name, number of places); a list's picture is picked automatically from the first place in it with a photo, then lists friends sent
  you, and a New list bubble that names it and opens it.
- **A list:** its name big, with an edit pencil on your own (rename) and, at the top right, Send (indigo) then a red bin (delete). A list is private: only friends you send it to can
  open it. A friend's
  list has a small chip with their picture and name, opening their profile. Then
  its places as standard rows in one card (swipe left to remove one from your own list), then a green "Add a place"
  bubble. That opens the place search: tapping a result adds it with a tick, tapping again takes it off; × closes.
- From a place's page, Add to list shows your lists as rows (tap one to add), a new list by name, and an optional note.
- Recipients open the current contents from Lists or Sent to you. Sent to you includes the sender and their note.

## Settings

White cards of standard rows, one per section (Profile, Account, Safety, About), each under a small grey name, with
the standard `RowSeparator` between rows, starting at the text.

- Your profile row opens Edit profile: photo, name, handle, bio, and home cities (add any number, swipe to remove).
  Cancel with changes asks to discard them.
- Your tastes: five optional questions (atmosphere, budget, crowds, novelty, pace) that go into Plan with AI prompts.
  Suggestions don't use them; they learn from your rankings.
- Account: email, sign out, delete account. Deleting an Apple account asks for a fresh Apple sign-in
  so Roam can revoke its Apple authorization while removing the account.
- Safety: Blocked people and Muted people (each can be undone from its list) and Your reports (status of reports
  you filed).
- About: Support, Privacy, Terms of use and version. Privacy covers app activity, crash data and bug reports (public on
  GitHub); Support says how to report a bug. Support and Terms end with a Contact card that emails the
  support address; Privacy ends with a link to the full published policy. Both come from `ROAM_SUPPORT_EMAIL` and
  `ROAM_PRIVACY_POLICY_URL`; Release builds fail without them, and Debug builds without them hide the links.

## Sheets

- **Log a place (opened from Log or + Add visit):**
  - The title and a glass × float at the top. Once the form scrolls, the title gives way to the dark fade with the ×
    on it; reading further down hides both (the title shows small on the fade), and any move back up brings them back.
  - The name with its city under it.
  - The feeling picker: Didn't like, Neutral or Liked it. It starts at Neutral and works straight away. Nobody is asked
    for a category: it comes from the place (Roam's, or Apple's place type), and a place with neither ranks with
    Activities.
  - A date chip: × clears it, and tapping it opens a calendar. Tapping a day picks it; Done picks the day shown.
  - The note has no Done button: tapping anywhere off it drops the cursor and puts the keyboard away, as does scrolling.
  - "Part of": a trip happening nearby, or Home, or any trip.
  - Add photos opens the picker; photos then swipe in a carousel. Each picked photo shows straight away as a plain tile
    that the photo fills in once it's read, and adding more moves to the first new one. Uploading shows nothing: Save
    can be tapped straight away and waits for any photo still uploading; only a failed upload shows (Retry).
  - A note, and who can see the visit.
  - Save saves the visit. A ranked log first asks "Which did you like more?" between pairs of places (Undo, Too tough
    and Skip as grey bubbles), then closes.
  - Offline, Save keeps the log on the phone, with its feeling, and closes; photos that couldn't upload wait with it. It
    goes up unranked when the connection is back, then waits on your Profile to be ranked. Log works offline for any
    place kept on the phone. Rank again and Edit still need the connection.
  - × with anything filled in asks to discard. Nothing is kept as a draft.
- **Edit a visit:** the same sheet, filled in. It can change the date, trip, photos, note and audience.
- **Log a city:** the same, plus "Add places" (search, one tap to add) and photos. The places you add are logged as been
  without ratings.
- **Log a country or state:** asks "Where in Norway?" and you add cities and places.
- **New trip:**
  - Name, then Start → End dates (both required).
  - "+ Add a city", which opens the city search. At least one city is needed.
  - × asks before discarding. Save is at the bottom.
- **Plan with AI:** copies a prompt for the city or country, or hands it to ChatGPT or Claude. The prompt has your
  tastes, the kinds of places you tend to love (cafés, museums: from your Liked rankings, once there are 3) and up to
  five places you liked.
