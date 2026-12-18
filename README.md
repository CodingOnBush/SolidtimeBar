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

## Requirements

- macOS 14 (Sonoma) or later
- Xcode or the Xcode Command Line Tools (`xcode-select --install`)

## Build and run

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
- The app is ad-hoc signed by `build.sh`, so it only runs on the Mac where you built it unless you sign it yourself.
- This project is not affiliated with Solidtime.

## License

[MIT](LICENSE)
