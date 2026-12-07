# Roam

**[Wiki](https://github.com/betreel/roam/wiki) · [Releases](https://github.com/betreel/roam/releases) · [Milestones](https://github.com/betreel/roam/milestones) · [Project board](https://github.com/orgs/betreel/projects/1) · [Bug reports](https://github.com/betreel/roam/issues?q=label%3Auser-reported-bug) · [Docs](docs/README.md)**

Roam is a social iOS travel app that helps users find places they might like through their friends. Users log the places they
go, and Roam ranks them by asking which they liked more. They can save places they want to go, plan trips with friends,
see where their friends have been, and get suggestions based on what they and their friends love.

https://github.com/user-attachments/assets/924d4326-0ede-432e-affe-a3f4171164e2

## Repo organization

- [Wiki](https://github.com/betreel/roam/wiki): our SE 463 deliverables and SE 490 presentations
- Releases: [Beta](https://github.com/betreel/roam/releases/tag/v1.0.0-beta) · [App Store](https://github.com/betreel/roam/releases/tag/v1.0.0)
- [Project board](https://github.com/orgs/betreel/projects/1): each use case, grouped by release and area, linked to its PRs
- [Bug reports](https://github.com/betreel/roam/issues?q=label%3Auser-reported-bug): user-reported bugs that get automatically filed by our bug reporter bot
- [Docs](docs/README.md): how the app works, its screens, design language and backend

## Key features

- **Log places** with photos, a note and the friends who came along.
- **Rank places** by answering "which did you like more?", so each user's list sorts itself.
- **Plan trips** by city, save places to a wishlist, and invite friends along.
- **Add friends** to see where they went, like and comment on their visits, and send each other places.

## Running it locally

Needs Xcode 26.3+ and XcodeGen.

```sh
./scripts/generate.sh
open Roam.xcodeproj
```

Run the `Roam` scheme on any iPhone simulator. A Debug build opens with sample data, so no backend is needed.
