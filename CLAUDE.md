# Roam agent instructions

Before you start, read:
- `docs/how-the-app-works.md`: the model, backend and key files.
- `docs/screens.md`: every screen and what each tap does. Update it when you change a screen.
- `docs/design-language.md` **before building or changing any UI**. It's how to make new components: reuse the
  existing rows, cards, buttons and chips, and build anything new from its tokens and patterns so it matches.

These, and the latest instructions from the team, override `docs/decisions.md` wherever they disagree.

## How to work

- **Branch off `main`** with a short descriptive name (for example `kieran/friends-tab-cards`). Don't commit to `main`
  directly, and never force-push a shared branch.
- **Commit as you go,** with plain-English messages that say what changed for the user.
- **When you're done, push your branch and open a PR against `main`.** The description should be:
  - a concise, human-readable list of what changed, written for someone who uses the app
  - screenshots of each changed screen (`xcrun simctl io <simulator-id> screenshot <file>.png`)
  - screen recordings of anything that moves or flows (`xcrun simctl io <simulator-id> recordVideo <file>.mov`)
- **No AI attribution** in commits or PRs: no `Co-Authored-By` trailer and no "Generated with" line.
- **Don't run the full test suites** day to day (unit and database tests pass; run them when you change logic).
  - Build with `./scripts/build.sh <simulator-id>` (XcodeGen, then build).
  - Install with `xcrun simctl install`, and launch to check.
  - When you change shared types or remove code, compile the tests with `xcodebuild … build-for-testing`.
- **Simulator:** iPhone 17, `CC85E084-8AB2-46F6-ABF7-12546336CCF5`, located in Waterloo.
- **Backend:** local Supabase in Docker. The tools are in `~/.local/bin` (`export PATH="$HOME/.local/bin:$PATH"`).
  - Schema changes are forward-only migrations in `supabase/migrations/`. Apply them with
    `supabase migration up --local`.
  - To look at data, run `docker exec supabase_db_roam psql -U postgres`.
  - A new edge function is only served after `supabase stop && supabase start`. Data survives the restart.
  - Demo login: `kieran@roam.test`. The password is in `scripts/fixtures/setup.py`. The demo seed is
    `scripts/fixtures/demo.py` and isn't idempotent (`plans_sql()` re-runs only trips, homes and visited cities).
- **Secrets:** the Google Places key lives in `supabase/functions/.env` (gitignored) as `GOOGLE_PLACES_KEY`. Never commit
  it, paste it anywhere or put any key in the app.
- **Logging (beta):** every new or changed screen and button joins the event trail (see `docs/telemetry.md`).
  - Screens get `.screenIdentifier(…)`.
  - Buttons get `.tapID(…)`, not `.accessibilityIdentifier`. `python3 scripts/tap_ids.py --check` lists any unnamed button or tap
    gesture; `--fix` names them.
  - Anything that matters gets `Log.action`, a quietly handled failure `Log.error`, slow work `Log.span`/`Log.measure`.
  - Never log typed text or secrets.
- **Feedback:** UI notes often come in quick succession. When a note reverses an earlier one, the latest wins. Remove
  the old version rather than keeping both behind a flag.

## Safety rules

These carry over from the first build and still apply.

- **Signing:** bundle `com.daniellarkin.roam`, team `H5V24G3F3D`, automatic signing. Never use team `6KKPN7P748`.
  Simulator builds use `CODE_SIGNING_ALLOWED=NO`; a simulator build doesn't prove Apple sign-in works.
- **Project file:** never hand-edit `.pbxproj`. Edit `project.yml` and rerun XcodeGen. Don't commit `*.xcodeproj`,
  DerivedData, build logs, secrets or local database volumes.
- **Secrets:** the app only ever holds the API URL and the publishable key; row-level security protects the data.
  Service-role keys, Apple signing and revocation secrets and other credentials stay server-side, never in the app,
  seed or logs. Never print the full `supabase status -o env`.
- **Local database:** fixture and reset commands are local only. Never add `--linked`, `--db-url` or `--project-ref`
  to them. `supabase db reset --local` destroys local rows, so use migrations for normal schema changes.
- **Hosted beta:** Supabase project `xnjzuotytfzyppubjcfi` (`roam-beta`) serves TestFlight. See `docs/hosted-beta.md`
  and `docs/apple-deployment-setup.md`. Don't reset its data, push its schema or deploy to it, and don't upload builds
  or submit to the App Store, unless the team asks.
- **Uploading builds** (TestFlight or App Store): every upload needs its own build number, and it comes from
  `project.yml`.
  - Before you archive, bump `CURRENT_PROJECT_VERSION` in `project.yml` through a PR and merge it, so two people never
    upload the same number. Never set the number on the command line or in Xcode instead.
  - Archive from an up-to-date `main` with `scripts/archive-beta.sh`, then upload with `scripts/upload-beta.sh`. In
    Xcode's Organizer, untick "Manage Version and Build Number".
  - `Config/ExportOptions.plist` stops Xcode renumbering a build whose number is taken, so a duplicate fails the upload.
    Bump the number and upload again; don't turn renumbering back on.
  - Record which commit and build number went up, and which build the App Store version uses, in
    `docs/app-store-review.md`.
- **No debug sign-in bypass** may reach a Release build.
