# SolidtimeBar

A tiny native macOS menu bar app to control your [Solidtime](https://www.solidtime.io) timer.

- Start a timer with a description and a project
- See the running time right in the menu bar
- Stop it in one click
- Restart one of your recent entries (same description, project and tags)
- Stays in sync with the web app (refreshes every 30 s and whenever you open it)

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
