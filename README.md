# SolidtimeBar

A tiny native macOS menu bar app to control your [Solidtime](https://www.solidtime.io) timer.

- Start a timer with a description and a project
- Focus sessions: pick a duration (15, 25, 45, 60 or 90 min) and the timer stops by itself at the end, with a sound and a notification
- While a timer runs, a green neon line fills the bottom of the menu bar smoothly, with a bold countdown centered in the menu bar
- See the remaining (focus) or elapsed time in the menu bar and in a large progress bar inside the menu
- Stop it in one click
- Restart one of your recent entries (same description, project and tags)
- Stays in sync with the web app (checks the running timer every 30 s, and reloads everything when you open the menu)
- Lightweight: no CPU use when no timer is running; while one runs, the countdown updates once per second and the progress is animated by macOS (Core Animation), so CPU stays near 0 %

Works with Solidtime Cloud and with self-hosted instances. It's a single Swift file with no dependencies. It talks to the Solidtime REST API using a personal API token.

> The interface is in French for now. Translations are welcome.

## Install with Homebrew

```bash
brew install --cask codingonbush/tap/solidtimebar
```

The app is installed in `/Applications`. Launch it from Spotlight or Launchpad; a timer icon appears in the menu bar. To update: `brew upgrade --cask solidtimebar`.

## Requirements

- macOS 14 (Sonoma) or later
- To build from source: Xcode or the Xcode Command Line Tools (`xcode-select --install`)

## Build from source

```bash
git clone https://github.com/CodingOnBush/SolidtimeBar.git
cd SolidtimeBar
./build.sh
open SolidtimeBar.app
```

A timer icon appears in the menu bar. To keep the app, move `SolidtimeBar.app` to `/Applications`. To launch it at login, add it under **System Settings › General › Login Items**.

## Setup

1. In Solidtime, open **Profile Settings › API Tokens** and create a token.
2. Click the timer icon in the menu bar, enter your Solidtime URL (for example `https://app.solidtime.io`, or your own domain) and paste the token.

The app uses the first organization of your account.

### Self-hosted: "Personal access client is not configured"

If creating an API token fails with this error, your instance is missing the Passport personal access client. On the server, from the folder that holds your `docker-compose.yml`, run once:

```bash
docker compose exec scheduler php artisan passport:client --personal --name="API"
```

See the [Solidtime self-hosting guide](https://docs.solidtime.io/self-hosting/guides/docker) for details.

## Notes

- The URL and token are stored in the app's user defaults (`~/Library/Preferences/local.solidtimebar.plist`), not in the Keychain.
- The app is ad-hoc signed by `build.sh` and is not notarized. The Homebrew cask removes the quarantine flag so Gatekeeper lets it open. If you download the zip from the releases page by hand, run `xattr -dr com.apple.quarantine /Applications/SolidtimeBar.app` once.

## Icon

The icon is drawn in code by `icon/make-icon.swift`. After changing it, run `swift icon/make-icon.swift` to regenerate `icon/AppIcon.icns` (and the `icon/AppIcon.png` preview), then commit both.

## Releasing

Push a tag such as `v1.1.0`. The `Release` workflow builds a universal app (Apple Silicon + Intel), publishes `SolidtimeBar.zip` as a GitHub release and updates the cask in [CodingOnBush/homebrew-tap](https://github.com/CodingOnBush/homebrew-tap). It needs a `HOMEBREW_TAP_TOKEN` secret with write access to that repository.
- This project is not affiliated with Solidtime.

## License

[MIT](LICENSE)
