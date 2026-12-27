# DevFriend: known limitations

What this build cannot do, and why. Where a limit applies, the app says so on screen with the same capability vocabulary (Available, Setup required, Running, Limited, Not supported, Interrupted). It never shows a simulated result instead.

## Verification gaps

- **No real-device testing yet.** The build was checked with automated tests and an Android emulator only. Real-device checks are listed in `TESTING_REPORT.md` as **pending**, not passed.
- **iOS has not been built.** It needs macOS and Xcode, which were not available. The iOS code (Swift device bridge, `Unsupported*` engines, Info.plist usage strings) has not been compiled.

## Platform limits

### iOS

iOS has no public API for the following, so they show **Not supported** with the reason, while the parts that do work stay available:

| Feature | What still works on iOS |
|---|---|
| Network simulation (VPN shaping, offline, DNS, blocking) | Speed test, network monitor, saved presets |
| Mock location and route playback | Route planning, geofence tester, GPX/KML import and export |
| Floating overlay and live screen capture | All screenshot-based inspector tools |
| Installed-apps list | Device overview and diagnostics |

### Network Lab (Android)

- **One VPN at a time.** Android allows one active VPN. Starting a simulation disconnects another VPN app, and the app warns before it does.
- **Domain blocking (NET-09) is Limited.** It works on hostnames seen in plain DNS through the VPN, plus explicit IP/CIDR rules. Apps that use DNS-over-HTTPS or DNS-over-TLS (Private DNS "strict" mode), or that cached addresses before the session, bypass it. Blocking a CDN address can also block other sites on it. URL paths cannot be blocked without TLS interception, which DevFriend does not do.
- **DNS failure (NET-10) is Limited.** It affects plain DNS (UDP 53) only, for the same reasons.
- **Shaping accuracy.** Caps are measured at the IP layer, so application payload throughput is about 3–5% below the cap. A cap cannot exceed the real network's capacity.
- **Latency is per direction.** Round-trip time grows by about twice the configured latency, and loss is applied independently each way. TCP retransmits lost packets, so request failure rates differ from the configured packet loss.
- **DevFriend is excluded from its own VPN**, so its controls and speed test keep working. A speed test run during a simulation measures the baseline, and is labelled that way.

### Location Lab (Android)

- **Developer setting required.** The user must select DevFriend as the *mock location app* in Developer options. Until then the screen shows **Setup required** with a shortcut.
- **Detection.** Apps can detect mock locations (`Location.isMock`). DevFriend does not hide mock status, by design.
- **No address search.** No geocoding provider is configured, so search covers coordinates and saved places.
- **No default map tiles** (ADR-09). Without a tile URL in Settings, the coordinate editor is used instead of a map.

### Device Lab

- **Identifiers.** IMEI, MAC address and serial number are shown as **Restricted** because Android 10+ does not expose them to ordinary apps.
- **Installed apps** shows launcher-visible apps only. `QUERY_ALL_PACKAGES` is not requested.
- **Values the OS does not expose** are shown as Unavailable, never estimated. This includes battery health percentage and live system-wide CPU usage.

### UI Inspector

- **Live tools need consent.** The colour picker and magnifier over other apps need MediaProjection consent each session (Android policy). Apps that set `FLAG_SECURE` appear black in captures.
- **Overlays** need the "Display over other apps" permission.

### API Lab

- **Scripts are a subset (ADR-08).** Scripts run in a sandboxed JavaScript subset interpreter written in Dart; this is not full Postman parity.
  - Not supported: `pm.sendRequest`, `require`, `eval`/`Function`, timers, `pm.visualizer`, `pm.execution.setNextRequest` flows, and some Chai chains (for example `sealed`, `frozen`, `respondTo`, `increase`/`change`).
  - Unsupported calls are detected before running and named in the result. Imported scripts stay disabled until the user enables them for the collection.
- **Auth types not supported:** Digest, Hawk, AWS Signature, NTLM, Akamai EdgeGrid, OAuth 1.0. An imported request using one of them is flagged before sending; the auth is never dropped silently.
- **Protocols (API-16, "Later"):** WebSocket, gRPC and GraphQL subscriptions are not supported. Plain GraphQL over HTTP works as a normal request.
- **TLS validation is always on.** There is no option to accept invalid certificates (spec security rule). Certificates from an authority you installed on the phone yourself (company proxy, mkcert) are not trusted either, which is Android's default for apps. Host names with an underscore behind a wildcard certificate work in API Lab on Android; this is not verified on iOS.
- **Postman connection (optional).**
  - Sync is one-way, from Postman to the phone. It imports collections, environments and workspace globals from the workspaces you select. Local edits are kept; a request changed on both sides is marked as a conflict, and a record deleted in Postman is marked, not deleted.
  - Writing back is limited to one request at a time (update or create), and only after you confirm the exact change. Folders, collections, environments, examples and deletions are never pushed. A failed or unconfirmed save is not retried automatically.
  - Browser sign-in works for the US data region only, because Postman's EU MCP server accepts API keys only. EU accounts connect with an API key.
  - Postman's monthly API quota and rate limits apply to the account. When they are reached, sync stops and says why.
  - Credentials are never included in a backup. After restoring, connect again.

### Dev Toolkit

- **Image utilities** can read WebP but cannot write it, because `package:image` has no WebP encoder. JPEG and PNG output are available.
- **OCR** bundles the Latin-script model only. Chinese, Devanagari, Japanese and Korean are not included, to keep the app size down.
- **Ping** uses TCP connect timing, labelled as such. ICMP echo is used only where the OS allows it.

## Open decisions for the product owner

These are also listed in `TECHNICAL_DECISIONS.md`.

1. **Release signing keys.** The identifier is now `com.devcatstudios.devfriend` on Android and iOS, and the build reads release signing from `android/key.properties`. The upload keystore, the Apple team and the App ID still have to be created (`RELEASE_CHECKLIST.md`). Until then, release builds are signed with the debug key. Keys are never committed.
2. **Speed-test provider (ADR-10).** Cloudflare is suggested and disclosed to the user, but needs approval.
3. **Map tiles (ADR-09) and geocoding.** No provider is bundled.
4. **Script subset scope (ADR-08).**
5. **Store policy.** Play declarations are needed for `VpnService` and the location, media-projection and special-use foreground services. Draft answers are in `RELEASE_CHECKLIST.md`.
6. **Dependency pin.** `permission_handler_android` is pinned to 13.0.1, because 14.x needs Android Gradle Plugin 9. Remove the override after upgrading AGP.
