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
open build/Kakaord.app
```

## Authentication

Kakaord uses a documented Discord bot token. Enter it on the login screen; a valid token is stored in Keychain as a generic password. Enable the Message Content Intent for the bot in the Discord developer portal so message text arrives through the Gateway and message endpoints.

Current MVP scope: bot login, guild and channel navigation, message history with older-message pagination, message sending, and live message/channel updates. Voice, media rendering, notifications, and user-account automation are out of scope.

See `docs/ARCHITECTURE.md`, `docs/RESEARCH.md`, and `docs/VM.md` for design, source research, verified VM constraints, and exact SSH/build workflow.
