# Roam

Roam is a social iOS travel app that helps users find places to love through their friends. Users log the places they
go, and Roam ranks them by asking which they liked more. They can save places they want to go, plan trips with friends,
see where their friends have been, and get suggestions based on what they and their friends love.

https://github.com/user-attachments/assets/4b126b7c-cc73-4b80-8b01-2865f277be73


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

## Learn more

How the app works, its screens, design language and backend setup are in [docs](docs/README.md).
