# App Store review preparation

Prepared on `codex/app_store_review` for **Roam: Places & Memories**, bundle
`com.daniellarkin.roam`, App Store Connect app `6822982847`. This is a draft for
review, not a claim that version 1.0 is ready to submit. The November 9 build 6
is the latest valid build in the **internal** TestFlight group (checked through
App Store Connect on November 12); an internal build is not a public App
Review approval. The release option is currently automatic after approval;
change it to **Manually release this version** if Daniel wants a separate
decision before public launch.

## Status — December 6, 2026

Version 1.0 is ready to submit once build 11 passes a real-iPhone check. Nothing has been submitted.

**Done**
- **Build 11 is selected** for version 1.0 and is in Roam Internal on TestFlight. It's `main` at `927cce1`, with the
  Terms line on the welcome screen. External TestFlight review approved build 8 on November 16.
- **App Privacy label** updated by the team with usage data, diagnostics and customer support (table below).
  `site/privacy.html`, the privacy manifest and Settings › Privacy all match it.
- **Screenshots:** five new 6.9" ones from build 11 (Discover, a city, Friends, Profile, Your travels), fixture
  data, in `build/app-store-screenshots/v11/`.
- **Review notes** describe the current app (`scripts/app-store-review-details.mjs`).
- **Demo account** (`appreview`) has completed setup and is friends with the 25 seeded beta members (126 visits on
  its Friends tab).
- **Account deletion works:** the `ROAM_BETA_SERVICE_ROLE_KEY` Actions secret is set on `betreel/roam`, the
  maintenance workflow succeeds, and it completed a real deletion on December 6. Bug-report screenshots are deleted
  with the account (migration `20261208000100`, applied).
- **Live policy pages** match `site/`.

**Left**
1. Install build 11 from TestFlight on an iPhone: sign in, log a place, add a friend, report, send a bug report,
   delete a spare Apple account, and sign in once as the demo account.
2. Submit: version 1.0 › Add for Review › Submit for Review. Release is Manual.

**Before or soon after launch (not blocking):** declare EU trader status; watch the report queue (the notes promise
action within 24 hours); set up SMTP so email sign-up can come back; move to Xcode 27 before April 2027 (ITMS-90725).
The bug button ships to everyone for now (team decision, December 6).

## Live App Store Connect check — November 12, 2026

Version 1.0 is `PREPARE_FOR_SUBMISSION`. No build is selected for App Review,
and the English (Canada) localization has no screenshots, description, keywords,
or support URL. The app localization has no privacy policy URL or subtitle.
App Review details do not exist yet. An age-rating declaration record exists,
but its answers were not audited. The App Privacy questionnaire could not be
verified through this API check. The version's release option is currently
`AFTER_APPROVAL` (automatic). A marketing URL and privacy-choices URL are
optional; their absence alone is not a blocker.

## Filled in App Store Connect — November 12, 2026

Set through the API with `scripts/app-store-listing.mjs`, `scripts/app-store-screenshots.mjs`,
`scripts/app-store-age-rating.mjs` and `scripts/app-store-review-details.mjs` (none of them submit):
description, keywords, promotional text, subtitle, copyright, category Travel, support and
privacy policy URLs, release type **Manual**, five 6.9" iPhone screenshots (fixture data),
age rating answers (user content, comments, social feed; 13+ override to match the Terms), and
App Review contact (Daniel Larkin, +1 780 381 5182, dxxxx441@gmail.com). Also set: availability in 174 territories (not mainland China, which needs an ICP filing), price Free,
content rights, the review demo account (`dxxxx441+appreview@gmail.com`, password in ignored `.env.review`,
created by `scripts/create-review-account.py`) and review notes, and build 7. App Privacy is published (see below). Still to do on the website: EU trader status. **Trader status decision (November 12): not a trader**
(free personal project, no purchases or ads); declare it under Business › Digital Services Act. Until it's
declared, Roam isn't available in the EU, but submission isn't blocked.

## Blocking checks before submitting

| Item | Current evidence | Ready when |
|---|---|---|
| Real iPhone run | **Done (team-reported, November 12):** the team tested the TestFlight build on iPhones | Re-check only what changes in build 7: Settings › Safety/Support rows and links, and Apple account deletion once revocation is deployed |
| iOS 18 compatibility | **Accepted (team decision, November 12):** the team considers its TestFlight testing sufficient; no iOS 18 simulator run is recorded | Raise the minimum OS if an iOS 18 problem is reported |
| Hosted account deletion and media cleanup | **Working (December 6):** `ROAM_BETA_SERVICE_ROLE_KEY` is set on `betreel/roam`; the workflow had failed every run since November 13 without it. Its first runs completed a queued deletion and removed five leftover media files | Confirm once more on build 11 with a spare Apple Account |
| Sign in with Apple revocation | **Deployed November 12:** key `CP8L433922` stored as `APPLE_TEAM_ID`/`APPLE_SIGN_IN_KEY_ID`/`APPLE_SIGN_IN_PRIVATE_KEY` Edge secrets on roam-beta; migration `20261112000100_apple_revocation_result.sql` applied; `delete-account` deployed (rejects unsigned calls with 401). Build 7 uses it | On build 7 from TestFlight, sign in with a spare Apple Account, delete it, and confirm the job completes and Apple shows Roam's access removed |
| Email signup and recovery | Hosted SMTP is deferred; Supabase's free sender only reaches team addresses. Review notes direct App Review to the pre-confirmed demo account and Sign in with Apple | Before wider launch: configure SMTP, apply the templates, verify confirmation and recovery from non-team addresses |
| Public policy and support | The app now links to them: Settings › Support/Terms email `ROAM_SUPPORT_EMAIL`, Settings › Privacy opens `ROAM_PRIVACY_POLICY_URL`. Release builds fail until both are set in `Config/Beta.xcconfig`. Both are set locally: support dxxxx441@gmail.com, policy https://larkindaniel.github.io/roam-site/privacy.html. The pages are published from the public `larkindaniel/roam-site` repo (copy of `site/`) via GitHub Pages | In App Store Connect, set Privacy Policy URL to https://larkindaniel.github.io/roam-site/privacy.html and Support URL to https://larkindaniel.github.io/roam-site/ . Keep `site/` and `roam-site` in sync when the text changes |
| User content safety | Members can report, block and mute; Settings › Safety again lists Blocked people, Muted people and Your reports (they were unreachable after the Settings trim); reports are stored for operator review | Daniel Larkin monitors the report queue, has a reachable contact channel, and documents content filtering and response actions |
| Content/data rights | Content rights declared as **uses third-party content** (Google Places and Wikipedia imagery; MapKit) | Check provider attribution requirements against the released UI |

The hosted worker deliberately accepts only `https://xnjzuotytfzyppubjcfi.supabase.co`
when `ROAM_WORKER_ENV=hosted` and requires its service key from the process environment.
The key must never be put in the iOS app, repository, or workflow file. GitHub
scheduled workflows run only from the repository's default branch; this branch
does not activate the schedule on its own. Check workflow run history after merge.
Draft public wording is in `docs/app-store-public-copy.md`. It contains explicit
contact and publication fields because no public inbox or domain was supplied;
do not submit a placeholder URL to Apple.

## App Store Connect packet

- **Name:** Roam: Places & Memories (existing app record).
- **Version:** 1.0, **build 7** (uploaded November 12, processed VALID, selected for the version and in Roam Internal on TestFlight). Builds 8, 9 and 10 have since gone to TestFlight; 9 and 10 came from other machines with numbers `project.yml` didn't have yet. Version 1.0 uses **build 11**: `main` at `927cce1` (the Terms line from #240), archived December 6 as build 10 and renumbered to 11 by Xcode's export because 10 was taken. `project.yml` reserves **build 12** for the next upload. `Config/ExportOptions.plist` now turns off that renumbering, so a duplicate number fails the upload instead of changing silently. Bump `CURRENT_PROJECT_VERSION` through a PR before every upload, so two people never upload the same number. From build 10 the welcome screen says signing in agrees to the Terms and Privacy Policy. The bug button stays in App Store builds for now (team decision, December 6); its public GitHub issues are disclosed in the privacy policy and on the Report a bug sheet.
- **Draft subtitle:** Keep track of where you go.
- **Draft description:** "Save places you want to visit, plan trips by city, and keep a record of places you have been. Add notes and photos to your visits, rank your favourites, and see what friends share with you. Choose who can see each visit."
- **Category:** select after checking the current product page; likely Travel.
- **Screenshots:** capture the shipping build with fictional, rights-cleared content. At least one current-size iPhone screenshot is required; provide a useful sequence showing My Places, a city, a visit and the Friends tab. Do not use Beli reference images or internal fixture screenshots with misleading content.
- **App privacy:** complete the questionnaire from the inventory below and publish a public policy URL. A bundled `.xcprivacy` file does not fill the App Store privacy questionnaire.
- **Age rating:** answer the current questionnaire with user-generated posts/photos and social features in mind. Do not guess a rating.
- **Review account:** provide a stable, preverified email/password account with sample content and working backend access; do not send a fixture account pointing to local Docker. Explain Apple sign-in and the audience controls in review notes.
- **Review notes:** explain that Roam is a social travel log, uses Supabase for account/data storage, MapKit for maps/search, and Google Places/Wikipedia for some place imagery. Include tested device/OS versions, any regional differences, and a support contact.
- **Other Connect fields:** support URL, description/keywords, copyright, content rights, country availability, export compliance, and the chosen manual release option. Complete any agreement or regional declaration that App Store Connect specifically requests.

### Data inventory for App Privacy answers

Roam **does collect data** in Apple's terminology because its hosted backend
stores information tied to members. The owner should verify the precise App
Store Connect categories and purposes against the shipping build and provider
contracts before publishing the label.

| Data | Evidence and use |
|---|---|
| Email address and Apple sign-in identity | Supabase Auth account, login, confirmation and recovery |
| User ID, handle, display name, bio, avatar and home city | Account and member profile |
| Visits, place/city history, ratings, notes, photos, saved places, trip plans and taste answers | Core travel log and planning features; each visit has an audience setting |
| Friends, trip membership, companions, direct shares, likes, comments, posts and notifications | Social features |
| Reports, blocks and mutes | Safety and moderation; reports retain an anonymized record after account deletion |
| App settings | Units, haptics and in-app notification preferences |
| Device location | Requested for nearby search/sorting. Check actual transmission to MapKit and any server endpoint before answering the precise-location question. The app works without permission. |
| Third-party content requests | MapKit, Google Places server-side, and Wikipedia imagery; confirm any IP/logging or image caching disclosures with their current terms |
| Optional AI prompt handoff | The app builds a prompt from taste answers and liked places locally. The member can edit and copy it, then open ChatGPT or Claude. The prompt is not sent to either service until the member chooses to paste it there. |
| App activity (since build 8) | `app_events`: screens, taps, navigation, actions, network calls (function name, status, size, timing), load timings and shown errors. Linked to the account (`app_sessions.user_id`; a signed-out session is claimed at sign-in). Never typed text. Kept 30 days. See `docs/telemetry.md` |
| Crashes and performance (since build 8) | Unclean exits, MetricKit crash and hang reports with stacks, MetricKit daily summaries (launch time, hangs, memory). Session rows hold app version, build, iOS version, device model and locale |
| Bug reports (since build 8) | Description, screenshots/recordings (signed in only), screen, device details and the activity trail, linked to the account. Published as a public GitHub issue on `betreel/roam` without name, handle or email (scrubbed of emails, phone numbers and ids); screenshots are not redacted. Account deletion removes the `bug_reports` rows and the member's `bug-reports` files, but not published GitHub issues or their `issues/` copies |

There is no ad SDK and no third-party analytics SDK; all telemetry goes to
Supabase. That does **not** make the answer to Apple's "Do you collect data?"
question "No," and it does not make Usage Data or Diagnostics "not collected."

## App Privacy label

**Published November 12, 2026** by Somang Larkin, before telemetry existed. **It is out of date:** builds 8
and later collect usage data, diagnostics and bug reports. Before submitting, edit the label in App Store Connect
(App Privacy › Edit) to the table below; the rows marked **new** are the changes. App Store Connect has no API for
this, so it's done on the website. `Roam/Support/PrivacyInfo.xcprivacy` and `site/privacy.html` (effective
December 6, 2026) already match it.

**Data collection: Yes.** Every type is **Linked to the user: Yes** and **Used for tracking: No**.

| Category | Data type | Purposes | Why |
|---|---|---|---|
| Contact Info | Email Address | App Functionality | Email sign-in and Apple relay email |
| Contact Info | Name | App Functionality | Display name on the profile |
| User Content | Photos or Videos | App Functionality | Visit photos and avatar |
| User Content | Other User Content | App Functionality, Product Personalization | Notes, ratings, comments, posts, lists, trips, reports; saved and visited places shape suggestions |
| Contacts | Contacts | App Functionality, Product Personalization | Friendships are a social graph in Apple's definition; friends' activity drives suggestions |
| Identifiers | User ID | App Functionality | Account ID |
| User Content | Customer Support (**new**) | App Functionality | Bug reports: description, screenshots, recordings |
| Usage Data | Product Interaction (**new**) | App Functionality, Analytics | Screens, taps, navigation and actions in `app_events` |
| Diagnostics | Crash Data (**new**) | App Functionality, Analytics | Unclean exits and MetricKit crash and hang reports |
| Diagnostics | Performance Data (**new**) | App Functionality, Analytics | Load and request timings, MetricKit launch time and memory |
| Diagnostics | Other Diagnostic Data (**new**) | App Functionality, Analytics | Device model, iOS and app version, error messages, network call results |

Not collected: Location (the device's position sorts results on the phone and is never stored on our
server), Health, Financial, Browsing/Search History (searches log only their length and result count),
Purchases, Sensitive Info, Other Data, Device ID (session ids are random per launch). The label becomes public when the product page goes live. If the app starts
collecting anything new, update the label and `site/privacy.html` together.

## Submission sequence

1. Finish the blocking checks and upload a signed build containing the fixes.
2. Fill the app version and App Privacy fields; upload truthful screenshots and provide a working review account.
3. Select the build, choose **Manually release this version**, then **Add for Review** and **Submit for Review**.
4. Respond to App Review messages. After acceptance, verify the hosted services again before manually releasing the version.

If the intended next step is **external TestFlight** instead, create an external
testing group, provide beta description/feedback/review information, add a build,
and submit that build to TestFlight App Review. This does not submit the app for
public App Store distribution.

Apple references: [submit an app](https://developer.apple.com/help/app-store-connect/manage-submissions-to-app-review/submit-an-app),
[complete review information](https://developer.apple.com/help/app-review/before-submitting-for-review/complete-review/),
[app privacy](https://developer.apple.com/help/app-store-connect/manage-app-information/manage-app-privacy/),
[screenshots](https://developer.apple.com/help/app-store-connect/reference/app-information/screenshot-specifications),
[age rating](https://developer.apple.com/help/app-store-connect/manage-app-information/set-an-app-age-rating),
[manual release](https://developer.apple.com/help/app-store-connect/manage-your-apps-availability/select-an-app-store-version-release-option),
[external TestFlight](https://developer.apple.com/help/app-store-connect/test-a-beta-version/invite-external-testers).
