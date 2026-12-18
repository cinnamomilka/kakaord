# Kakaord

Kakaord is a native Objective-C/AppKit Discord client for Mac OS X 10.9.5 (Mavericks), built with the Command Line Tools compiler and GNU Make.

## Build on the target VM

```sh
scripts/vm-build.sh
scripts/vm-test.sh
scripts/vm-run.sh 'cd /Users/milena/kakaord && make probe-wss'
scripts/vm-launch.sh
```

Or directly on the Mavericks VM:

```sh
cd /Users/milena/kakaord
make all
make test
make probe-wss
open build/Kakaord.app
```

The app bundle is `build/Kakaord.app`. Launch logs go to `~/Library/Logs/Kakaord.log` on the VM.

## Using the client

1. Create a Discord bot and enable **Message Content Intent** in the Discord Developer Portal.
2. Launch Kakaord, enter the bot token in the secure login field, and choose **Sign In**.
3. Choose a server in the sidebar, then a text channel. History loads newest messages first; **Load Older** fetches older pages.
4. Type in the composer and press Return or **Send**. Incoming Gateway events update the open channel live.

Tokens are validated against `GET /users/@me` and stored in Keychain (generic password, service `com.kakaord.Kakaord`, account `discord-bot-token`) when the Mac login keychain is available. If the keychain is locked or denies access (for example OSStatus -25308 / `errSecInteractionNotAllowed`), sign-in still succeeds for the current session, Kakaord warns that the token was not saved, and nothing is written to preferences or logs. Unlock the login keychain in Keychain Access if you want the token remembered across launches. Logs never include tokens or Authorization headers.

## Verification status

Verified on the Mac OS X 10.9.5 VM (Apple LLVM 6.0, x86_64):

- Clean `make all` build with `-fobjc-arc -mmacosx-version-min=10.9` and no warnings.
- `make test`: model parsing and snowflake preservation tests pass.
- `make probe-wss`: certificate-validated native CTNetwork WebSocket upgrade and Gateway Hello pass.
- `open build/Kakaord.app`: process stays alive, logs `Kakaord launched`, and displays the native login window.

Authenticated account/guild/message flows were not exercised in the automated test because no bot token was supplied to this session. Enter a bot token on the VM to run the live client smoke test.

## Scope and limitations

- Authentication is a documented bot token. User-account self-bot automation, password/CAPTCHA/QR login, and OAuth bot-install flows are not implemented. Bots cannot use friends or group DMs.
- Gateway v10 uses plain JSON only; zlib-stream and binary ETF are not used. Core intents request GUILDS, GUILD_MESSAGES, DIRECT_MESSAGES, and MESSAGE_CONTENT.
- The client covers login, guild/channel navigation, message history pagination, sending, and live message/channel updates. Voice, notifications, media/image rendering, upload UI, reactions, and persistent message caching are future work.
- REST requests are serialized with rate-limit header/429 backoff; request bodies are JSON (no multipart upload UI).

See `docs/ARCHITECTURE.md`, `docs/RESEARCH.md`, and `docs/VM.md` for design, source research, verified VM constraints, and exact SSH/build workflow.
