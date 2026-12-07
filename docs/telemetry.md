# Beta telemetry: event trail, bug reports, latency and crashes

All of it goes through one pipeline into Supabase. There's no third-party SDK and no extra account.

```
app ──Log.*──▶ Telemetry (memory + a file per session) ──every 15 s / on background──▶ log_events() ──▶ app_events
                                                                                                      app_sessions
bug button ──▶ Report a bug ──▶ bug-reports bucket + submit_bug_report() ──▶ bug_reports ──▶ bug-report-issue ──▶ GitHub issue
```

## What gets recorded on its own

| Kind | From | What |
|---|---|---|
| `screen` | `.screenIdentifier(_:)` | each time a screen shows, with `since_tap_ms` (how long after the tap that opened it) |
| `tap` | `.tapID(_:)` and `TapRecorder` | named buttons by their id, system bar buttons by their label, anything else as `unnamed` with x/y |
| `nav` | `AppRouter`, setup steps | tab changes, push, back, pop to root, sheets opening and closing |
| `network` | `NetworkRecorder` (URLSession metrics) | every request: `rpc.<function>`, `auth.*`, `storage.<method>.<bucket>`, `fn.<function>`, with status, bytes and ms; `wait_ms` (sent until the server's first byte, so server time apart from connecting and downloading) and `server_timing` (a function's own `Server-Timing` breakdown: `google-place` sends `db` and `google` time with their call counts, summed across lookups run side by side, and `total`; `prepare-media` sends `storage`, `download`, `inspect`, `db` and `total`) |
| `timing` | `Log.span` / `Log.measure` | main screen loads (`load.feed`, `load.discover`, `load.place`, …), how long after the app started Discover first showed suggestions (`launch.discover_shown`, `from`: `saved` or `server`), when the Roam loading screen lifted (`launch.curtain_lifted`, with `reason`: `ready`, `time_limit`, `other_tab` or `after_setup`, and how many first-screen `photos` it waited for), how long the Friends and Profile tabs waited for Discover at launch (`launch.waited_for_discover`; opening from saved copies logs the actions `auth.opened_from_saved_profile`, `discover.opened_from_saved`, `feed.opened_from_saved` and `myplaces.opened_from_saved`; the tabs out of sight log `launch.tab_built` with `tab` and `ms` after the start when they're built behind Discover, and the Profile tab's off-the-main-thread read of its saved places `myplaces.read_saved`), working out the globe's shading before it's built (`globe.prepare_shading`, with `places`), Wikipedia lookups (`load.wikipedia`, with `found` and how many `requests` it took), photo uploads (`photo.read`: picking a photo until its bytes are read, iCloud download included; `photo.upload`: upload plus `prepare-media`; `log.save_waited`: how long Save waited for photos still uploading, only when it had to), photos (`image.uploaded` and `image.web`, with `from`: `phone` or `server`/`web`, and `kb`, and `size: small` when unpacked at a small spot's size; memory hits aren't logged) and heavy work (`compute.image_prepare`). The photo folder trimming itself logs `image.cache_trimmed` (an `action`) |
| `error` | `SupabaseBackend.map`, `roamMessage` | `backend`: why a call failed (server code and message, network error, what didn't decode); `shown`: every error message a screen shows |
| `action` | `ConnectionMonitor`, `InlineRetryView` | `connection.offline`, `connection.online` (with `offline_seconds`), and `connection.auto_retry` when a Try again card reloads itself on reconnecting |
| `timing` | `OfflinePack` | `offline.pack`: how many `places` it set out to keep, whether it was a `full` pack (Wi-Fi) or trips only, and how many it `kept`; failures log `offline.pack` as an `error` |
| `action` | `OfflineLogs` | `offline.log_queued` (with `kind` and whether it has `photos`) when a log is kept on the phone, `offline.logs_sent` (with `count`) when they go up; a log the server turns down logs `offline.log_send` as an `error` |
| `action` | `LibraryStore` | `offline.bookmark_queued` (with `saved`) when a save or unsave waits on the phone, `offline.bookmarks_sent` (with `count`) when they go; one the server turns down logs `offline.bookmark_send` as an `error` |
| `crash` | `CrashRecorder` | `unclean_exit` (the last session ended while the app was open), MetricKit `crash` and `hang` reports with stacks |
| `lifecycle` | app | launch, foreground, background, MetricKit daily summaries (launch time, hangs, peak memory, memory exits) |

Signed-out screens log too; a session is tied to whoever signs in during it.

## Adding to it when you build something

- **Buttons:** use `.tapID("thing-action")` instead of `.accessibilityIdentifier` on every button, link and toggle.
  It's the UI-test id and the name its taps log under. Run `python3 scripts/tap_ids.py --check` to list anything
  unnamed. `--fix` names it from its label, and taps on `onTapGesture` views get a `TapRecorder.named` call.
- **Failures:** logged on their own. Every backend failure logs its real reason (`error` / `backend`: the server's
  code and message, the network error, or the field that didn't decode). Every message a screen shows logs as
  `error` / `shown`.
- **Screens:** give each new screen `.screenIdentifier("name")`. If it's a sheet or full-screen cover, use
  `.screenIdentifier("name", sheet: true)`, so it counts as the current screen until it closes. Pages pushed on a tab
  take the current screen from `AppRouter`; give a new route a name in `AppRouter.screenName`. Sections inside a page
  use a plain `accessibilityIdentifier`, not `screenIdentifier`.
- **Things that matter:** `Log.action("log.saved", ["score": "8.1"])`.
- **Failures you handle quietly:** `Log.error("photo.upload", error)`.
- **Slow things:** `let span = Log.span("load.trip"); defer { span.end() }`, or wrap in `Log.measure("x") { … }`.
- **Never** log what people type (notes, messages, search text, passwords) or anything secret. Ids and place names
  are fine.

## Switching things on and off

One row, read by the app at launch:

```sql
update telemetry_settings set events_enabled = false;          -- stop the trail
update telemetry_settings set bug_reports_enabled = false;     -- hide the bug button (it only shows in TestFlight builds anyway)
update telemetry_settings set muted_kinds = '{network}';       -- drop one kind (screen, tap, nav, network, …)
update telemetry_settings set event_retention_days = 14;       -- how long events are kept
```

## Keeping storage small

- Device and app details are stored once per session, not on each event.
- Props are capped at 500 characters each and 16 KB in total, and batches at 200 events.
- A daily `pg_cron` job (`prune-app-events`) deletes events past the retention window (30 days by default). Sessions
  and bug reports stay.
- Roughly 200 bytes per event. A tester using the app for 20 minutes makes about 400 events, so 80 KB. 50 testers
  doing that every day is about 4 MB a day: roughly 120 MB at 30 days' retention, or about 250 MB with indexes. The
  free tier holds 500 MB. If it gets tight, lower `event_retention_days` or mute `network`.
- Each install keeps at most 2,000 unsent events on the phone, and drops leftovers older than a week.

## Reading it

```sql
-- A bug report, and what the tester did up to it (with their previous session first, if they reopened the app to report)
select * from bug_reports order by created_at desc;
select session, seq, at, kind, name, screen, duration_ms, props
from bug_report_trail where report_id = '…' and kind <> 'network' order by part, at, seq;

-- The same report's network calls
select session, seq, at, name, duration_ms, props ->> 'status' as status, props
from bug_report_trail where report_id = '…' and kind = 'network' order by part, at, seq;

-- Everything someone did in a session
select seq, at, kind, name, screen, duration_ms, props from app_events where session_id = '…' order by seq;

-- What's slow: p50 / p95 per call, screen load and computation over the last week
select * from latency_last_7_days;

-- Crashes, hangs and unclean exits
select * from recent_crashes;
```

### Checking the speed work

Each query groups by the app's build, so an old build and a new one sit side by side. That only works when every
TestFlight build gets its own build number. `launch.discover_shown`, `server_timing`, `wait_ms`, `photo.*`,
`log.save_waited`, small photos and the memory figures only exist from the builds that log them; the request counts,
`auth.token`, `fn.google-place` and `rpc.my_profile` compare across all builds.

```sql
-- Opening the app: how long until Discover showed suggestions, and from where (new builds only)
select s.build, e.props->>'from' as source, count(*) as launches,
       percentile_cont(0.5) within group (order by e.duration_ms)::int as p50_ms,
       percentile_cont(0.95) within group (order by e.duration_ms)::int as p95_ms
from app_events e join app_sessions s on s.id = e.session_id
where e.name = 'launch.discover_shown' group by 1, 2 order by 1, 2;

-- Opening the app: requests in the first 10 seconds, sign-in refreshes and photo lookups, per launch
with launches as (select session_id, at as t0 from app_events where name = 'app.launch')
select s.build, count(distinct l.session_id) as launches,
       round(count(*) filter (where e.kind = 'network')::numeric / count(distinct l.session_id), 1) as requests_per_launch,
       round(count(*) filter (where e.name = 'auth.token')::numeric / count(distinct l.session_id), 2) as token_refreshes_per_launch,
       round(count(*) filter (where e.name = 'fn.google-place')::numeric / count(distinct l.session_id), 1) as photo_lookups_per_launch,
       percentile_cont(0.5) within group (order by e.duration_ms) filter (where e.name = 'rpc.my_profile')::int as profile_p50_ms
from launches l join app_sessions s on s.id = l.session_id
join app_events e on e.session_id = l.session_id and e.at between l.t0 and l.t0 + interval '10 s'
group by 1 order by 1;

-- Photo uploads: reading the picked photo, the upload with its server check, the check's own steps, and Save waiting
select s.build, e.name, count(*) as n,
       percentile_cont(0.5) within group (order by e.duration_ms)::int as p50_ms,
       percentile_cont(0.95) within group (order by e.duration_ms)::int as p95_ms
from app_events e join app_sessions s on s.id = e.session_id
where e.name in ('photo.read', 'compute.image_prepare', 'storage.post.visit-media', 'fn.prepare-media', 'photo.upload', 'log.save_waited')
group by 1, 2 order by 1, 2;

select s.build, substring(e.props->>'server_timing' from 'inspect;dur=(\d+)')::int as inspect_ms,
       substring(e.props->>'server_timing' from 'total;dur=(\d+)')::int as total_ms, e.duration_ms as seen_by_app_ms
from app_events e join app_sessions s on s.id = e.session_id
where e.name = 'fn.prepare-media' and e.props ? 'server_timing' order by e.at desc limit 20;

-- Photos: where they came from (the phone or the internet), and small versions
select s.build, e.name, coalesce(e.props->>'size', 'full') as size, e.props->>'from' as source, count(*) as n,
       percentile_cont(0.5) within group (order by e.duration_ms)::int as p50_ms
from app_events e join app_sessions s on s.id = e.session_id
where e.name in ('image.uploaded', 'image.web') group by 1, 2, 3, 4 order by 1, 2, 3, 4;

-- Memory, from iOS's daily summaries: peak use and how often the app was closed for using too much
select s.build, e.props->>'peak_memory_mb' as peak_mb, e.props->>'background_memory_exits' as background_memory_exits,
       e.props->>'foreground_memory_exits' as foreground_memory_exits, e.at::date as day
from app_events e join app_sessions s on s.id = e.session_id
where e.name = 'metrickit.daily' order by e.at desc limit 30;
```

Screenshots and recordings are in the private `bug-reports` bucket (Dashboard → Storage).

MetricKit stacks aren't symbolicated. Symbolicate them against the build's dSYM, or use TestFlight's own crash
reports (App Store Connect → TestFlight → Crashes), which are.

## Offline

A report sent with no connection is kept on the phone (`OfflineBugReports`: a folder per report in Application Support,
with its screenshots and recordings as files) and the sheet says "Saved. It sends when you're back online." Saved
reports go, oldest first, at launch, on coming back from the background, and when the connection returns, the same
moments offline logs are sent. While offline, the no-wifi circle sits just left of the bug button.

## GitHub issues

The `bug-report-issue` edge function opens an issue for each report.

The repo is public, so anyone can read these issues. Each one has what helps fix the bug and nothing that identifies
the tester:

- **In:**
  - the tester's description
  - their screenshots, shown in the issue
  - recordings, as links

  Attachments are committed to the `bug-report-attachments` branch, which never touches `main`, so GitHub can show
  them. If that fails, the issue links to a copy in Supabase storage instead. That copy has a random name, so the
  tester's account id isn't in the link, and the link lasts a year.
  - the app version, iOS version and device
  - the screen it was sent from
  - two SQL queries, one for what the tester did and one for the network calls (the steps themselves stay in Supabase)
- **Out:**
  - who sent it
  - emails (`[email]`) and phone numbers (`[number]`), in the description too

Ids in the description show as `[id]`.

Issues are opened by the **Roam Bug Reporter** GitHub app, so they show as the bot's, not a team member's. To turn it on
for the hosted beta:

1. In the betreel org, go to Settings → Developer settings → GitHub Apps → New GitHub App. Turn the webhook off, and give
   it **Issues: read and write** and **Contents: read and write**, nothing else. Contents is for committing attachments
   to their branch. Protect `main` (Settings → Branches) so the app can't change it.
2. On the app's page, note the App ID, generate a private key (a `.pem` download), and install it on `betreel/roam` only.
3. Run `supabase secrets set GITHUB_APP_ID=… GITHUB_APP_PRIVATE_KEY="$(base64 -i <key>.pem)" GITHUB_REPO=betreel/roam --project-ref xnjzuotytfzyppubjcfi`,
   then delete the `.pem`.
4. Deploy it with the rest: `python3 -I scripts/deploy-beta.py deploy` (see `docs/hosted-beta.md`)

Without those secrets the function does nothing, and the reports are still saved. Locally, a fine-grained personal
access token in `GITHUB_TOKEN` works in place of the app (issues then show as yours): put it and `GITHUB_REPO` in
`supabase/functions/.env` and restart Supabase.

Issues get the `bug` and `user-reported-bug` labels. Create `user-reported-bug` in the repo once (Issues → Labels),
because the app can only add labels that already exist.

## Privacy

Telemetry is disclosed in the privacy policy (`site/privacy.html`, "App activity, crashes and performance" and
"Bug reports"), the in-app Privacy and Support pages (`HelpViews.swift`), the Report a bug sheet's footnote, the
privacy manifest (`Roam/Support/PrivacyInfo.xcprivacy`) and the App Store privacy label (`docs/app-store-review.md`).
When you log something new, check it still fits what those say:

- Never what people type, their location or photo contents. Logging any of these needs the label, manifest and policy
  changed first.
- A new kind of data, or a new place it goes (another service, a public page), changes all of them together.
- Bug report issues are public. Anything added to an issue must leave out who sent it.
- Account deletion removes `app_sessions`, `app_events` and `bug_reports` rows (they cascade from the user) and the
  member's folder in the `bug-reports` bucket (queued for the Storage cleanup worker; the job stays open until it's
  empty). Published GitHub issues, their committed attachments and the `issues/` copies in the bucket stay. The policy
  says so and offers removal by email.

## Why not a hosted tool

Sentry (crashes, traces, breadcrumbs) or PostHog (product analytics and session replay) would give dashboards and
symbolicated stacks for free. But each is another SDK, another account and another place the data lives. At beta
scale Postgres handles this volume easily, and percentiles in SQL are enough. ClickHouse only pays off at millions of
events a day. If crash stacks become the bottleneck, add Sentry for crashes alone and keep this trail.

## Testing it

- `supabase/tests/10_telemetry_test.sql` (run with `supabase test db --local`) covers:
  - members can't read the tables or views, and the settings are readable signed out
  - signed-out sessions are claimed at sign-in, and nobody else can write to or mark someone's session
  - repeated batches are ignored, unknown kinds dropped, and batches over 200 refused
  - the switches: events off, bug reports off, muted kinds
  - report rules: a description, at most six attachments, only your own files, words only when signed out
  - the trail stops at the report and puts the previous session first, but only when it was recent
  - the server can read reports and record the issue
  - clean-up removes old events
- `node --test supabase/functions/bug-report-issue/scrub.test.mjs` checks what's taken out of public issues: emails,
  phone numbers and ids. Dates, times, coordinates, sizes and place names stay.
- `python3 scripts/tap_ids.py --check` lists any button or tap gesture without a name.
- An end-to-end check is to use the app for a minute, send a report, and read its trail with the two queries in the
  issue.
