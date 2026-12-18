# Research notes

Checked 2026-12-18. VM observations below were executed from this workspace; external source findings are attributed and must not be read as VM verification.

## Verified on the target VM

- Mac OS X 10.9.5 build 13F1911, x86_64 Darwin 13.4.0.
- `/Library/Developer/CommandLineTools` with Apple LLVM 6.0 (`clang-600.0.57`), Make 3.81, Git 1.9.5, rsync 2.6.9, curl 7.30.0 (SecureTransport), zlib 1.2.5. There is no full Xcode app or standalone MacOSX SDK directory; clang finds system headers and frameworks without `-isysroot`.
- Objective-C ARC + AppKit compiled, linked, and ran (`NSView` probe).
- `/usr/bin/curl` with default certificate validation returned HTTP 200 for `https://discord.com/api/v10/gateway` with `{"url":"wss://gateway.discord.gg"}` and HTTP 200 for the 256x256 PNG at `https://cdn.discordapp.com/embed/avatars/0.png`.
- System `/usr/bin/openssl` is 0.9.8zg and fails the Gateway TLS hello with `tlsv1 alert protocol version`. Do not build the network stack on that binary.
- A certificate-validated NSStream/CFNetwork TLS connection to `gateway.discord.gg:443` opened and exchanged data with the upgraded system stack. The final Hello assertion is tracked by `make probe-wss` and smoke evidence.

## Prior art

- DiscordMessenger/dm, commit `e928e6e2e4e566f93f876dad95cb747e6d741d77`: C++11 Windows frontend with a useful core/UI split and message pagination/cache ideas. It uses REST/Gateway v9, plain JSON, manual token entry, no documented intent flow, minimal heartbeat/ACK handling, no Resume, plaintext token persistence, and Windows-specific networking. Treat it as an idea source, not a protocol reference.
- dosdude1/discord-lite, commit `815d344b180a48aefb593c944b1a2af81838f8f0`: Objective-C AppKit client for very old macOS using a bundled libcurl/OpenSSL backend and old Gateway semantics. Shows the controller split and native legacy feasibility; it disables TLS certificate verification and must not be copied.
- Jazzzny/Discord-Legacy-Patcher: restores the Electron client on legacy macOS with an embedded modern runtime. Evidence that old systems need a modern TLS/runtime path; not native Cocoa source.

## Discord API constraints

Sources: `https://docs.discord.com/developers/reference.md`, `topics/oauth2.md`, `topics/rate-limits.md`, `events/gateway.md`, `events/gateway-events.md`, `resources/message.md`, `resources/channel.md`, `resources/guild.md`.

- API v10 is current; v6 and older versions are deprecated or discontinued.
- Current documented auth covers bot tokens and OAuth2. The docs prohibit automating standard user accounts outside OAuth2/bot APIs. Kakaord uses bot tokens and documents the resulting product limits (for example, bots cannot have friends or join group DMs).
- REST limits use per-route buckets and headers, with 429 JSON `retry_after`. Serialize requests and honor server limits instead of assuming fixed quotas.
- Gateway Hello supplies the heartbeat interval. Use jitter, ACK timeout handling, Resume with `resume_gateway_url`/`session_id`/`sequence`, and fresh Identify on invalid non-resumable sessions. v10 accepts plain JSON, ETF, zlib-stream, and zstd-stream; plain JSON is the initial choice.
- Message history uses `before`/`after`/`around` and `limit`; sending accepts up to 2000 characters for content. Message content for bot gateway events requires the privileged MESSAGE_CONTENT intent enabled in the portal.

## Mavericks Cocoa decisions

- Use programmatic AppKit controllers and Auto Layout constraints; avoid storyboards, Swift, NSVisualEffectView (10.10), NSLayoutAnchor (10.11), and UserNotifications (10.14).
- `NSOutlineView` and view-based `NSTableView` exist on 10.9. Use `NSJSONSerialization`, `NSDateFormatter` with POSIX locale, and Security.framework Keychain APIs.
- There is no `NSURLSessionWebSocketTask` on 10.9. Kakaord uses CFNetwork TLS streams with a small RFC 6455 client. TLS peer host is set and system certificate validation remains enabled.

## Final transport probe evidence

`tests/KAWSSProbe.m` runs on the 10.9.5 VM with negotiated system TLS, peer host `gateway.discord.gg`, and normal certificate validation. It performs a raw RFC 6455 upgrade request and passes when the response is `HTTP/1.1 101` and the Gateway Hello payload contains `heartbeat_interval`:

```
PASS: certificate-validated WSS upgrade and Gateway Hello (1117 bytes)
```

The VM does not need a bundled TLS library for the core REST and Gateway transport. The implementation still keeps TLS enabled and never disables peer validation.
