# Kakaord architecture

Kakaord is a native Objective-C/AppKit client for Mac OS X 10.9.5. It uses Discord API and Gateway v10 with plain JSON. The first supported authentication mode is a documented bot token for a controlled guild; tokens are stored only in Keychain.

## Module boundaries

| Module | Owns | Main interface |
| --- | --- | --- |
| KAModels | JSON DTOs and snowflakes as strings | `KAUser`, `KAGuild`, `KAChannel`, `KAMessage`, `KAAttachment` |
| KAKeychain | Generic-password token storage | `KAKeychain` |
| KARestClient | Serial REST queue, auth headers, rate limits, JSON and multipart requests | `KARestClient` |
| KAWebSocket | RFC 6455 over CFNetwork TLS streams | `KAWebSocket`, `KAWebSocketDelegate` |
| KAGateway | Hello, Identify, heartbeat/ACK, dispatch, resume and reconnect | `KAGateway`, `KAGatewayDelegate` |
| KASession | Login validation, guild/channel/message cache, gateway event application | `KASession`, `KASessionDelegate` |
| AppKit controllers | Login, split-view navigation, message table, composer, connection status | `KAAppDelegate`, `KALoginWindowController`, `KAMainWindowController` |

Headers in `src/` are the shared contracts. Implementations stay behind those interfaces so REST/Gateway, session state, and UI can be developed and reviewed independently.

## Threading

- AppKit creation and all UI changes run on the main thread.
- `KARestClient` performs blocking network requests on one private serial queue and rate-limits before each request. Completion blocks run on the main queue.
- `KAGateway` owns its WebSocket run-loop thread, sends periodic heartbeats, and dispatches JSON events on the main queue.
- `KASession` serializes cache updates and publishes delegate changes on the main queue.

## Authentication and secrets

Login accepts a bot token through `NSSecureTextField`, validates it with `GET /users/@me`, and stores successful tokens as generic-password items in Keychain under service `com.kakaord.Kakaord` and account `discord-bot-token`. Logs never include tokens or authorization headers. No password, captcha, QR, or automated user-account login is implemented.

## Core data flow

1. Login validates the token and loads the current user, guilds, and guild channels through REST.
2. Selecting a channel loads the newest 50 messages with `GET /channels/{id}/messages?limit=50`; the table shows them oldest first.
3. Sending uses `POST /channels/{id}/messages` with JSON content. A successful response or `MESSAGE_CREATE` inserts one message; IDs deduplicate both paths.
4. Gateway `READY` supplies the session and resume URL. `MESSAGE_CREATE`, `MESSAGE_UPDATE`, `MESSAGE_DELETE`, `CHANNEL_CREATE`, `CHANNEL_UPDATE`, and `CHANNEL_DELETE` update the session cache.
5. REST authorization uses `Authorization: Bot <token>`. Gateway Identify carries the raw token, properties, and intents. Default intents request GUILDS, GUILD_MESSAGES, DIRECT_MESSAGES, and MESSAGE_CONTENT. The bot must have Message Content Intent enabled in the developer portal.

## Protocol constraints

- Base REST URL: `https://discord.com/api/v10`.
- Gateway URL: fetched from `GET /gateway`, then opened as `wss://host/?v=10&encoding=json`.
- Snowflakes remain decimal strings end to end.
- Heartbeat waits a random part of the interval after Hello, then repeats every interval. A missing ACK, reconnect opcode, or resumable close triggers reconnect with Resume when session state exists.
- Transport compression (`zlib-stream`) and binary ETF are not used in the initial client.
- Attachment, CDN, media, voice, reactions, and notifications are follow-up work after core message flow is verified.

## Build and packaging

The GNU Make build compiles with ARC and `-mmacosx-version-min=10.9`, links Cocoa, Foundation, Security, and CFNetwork plus system zlib, and assembles `build/Kakaord.app`. The target VM has Command Line Tools rather than full Xcode, so no `.xcodeproj` or `xcodebuild` is required.

## Verification

- `make test` runs model and protocol unit tests on the target VM.
- `make probe-wss` performs a certificate-validated native WSS upgrade and expects Gateway Hello.
- `scripts/vm-build.sh`, `scripts/vm-test.sh`, and `scripts/vm-launch.sh` sync, build, test, launch, and collect app logs on Mavericks.
- Authenticated live checks require a user-supplied bot token entered on the VM; no token is checked into the repository.
