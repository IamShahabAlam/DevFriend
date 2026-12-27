# Changelog

## Unreleased

### API Lab: TLS and environment search
- **Host names with an underscore.** Requests to hosts such as `my_api.example.com` with a wildcard certificate failed with a TLS error, because Dart's TLS library refuses that combination. They now work on Android.
- **TLS handshake errors.** Requests to servers that do not send their intermediate certificate, or whose root is only in Android's updatable store, failed with "Handshake error in client". On Android the system's own trust check now completes the chain. Expired, mismatched, self-signed and unknown-authority certificates are still refused.
- **TLS error messages** say what is wrong with the certificate, in requests, OAuth 2.0 token requests and the Postman connection.
- **Environment sheet.** A search field filters environments by name.

### API Lab: environments, variables and rollback
- **Environments.** New search over names, keys and values. An environment opens in place with its variables, and create, rename, duplicate, delete and discard work from the same section. The first environment you create becomes active.
- **Variables in requests.** Typing `{{` suggests the variables you can use. Unresolved variables are listed under the URL, each with ways to fix it: similar names, an environment that defines it, or creating it.
- **Postman environments** accept variables that exist only on this phone. They are used in requests but never uploaded.
- **Roll back local changes.** Changes to anything synced from Postman can be reviewed and discarded, one item at a time or all at once, from Needs attention and the request editor. Rollback returns to the last synced version and never writes to Postman. If Postman has a newer version, the next sync brings it in.
- **Search** covers request paths and shows them with the match highlighted. History is searchable too.
- **Responses** have JSON syntax colours in light and dark.
- **Fixes.** Variable names with a stray space now resolve. "Use Postman version" keeps secret auth values. Deleting a secret variable also deletes its stored value.

### App-wide layout
- Fields, buttons, cards and lists are more compact, with fewer explanatory texts. Privacy, safety and capability notices are kept.
- On wide screens the bottom actions line up with the content.
- Text dialogs no longer break while closing (API Lab, Location Lab and UI Inspector).

### Release identity
- The app id is now `com.devcatstudios.devfriend` on Android (application id, namespace and Kotlin packages) and iOS (bundle id). The JNI class path, R8 keep rule and OAuth redirect scheme follow it. Builds with the old `com.example.devfriend` id are a separate app and keep their own data.
- Android release builds are signed from `android/key.properties` (template: `android/key.properties.example`). Without it they fall back to the debug key and Gradle prints a warning.
- New `docs/RELEASE_CHECKLIST.md`: signing steps for both platforms and draft Play Console declarations.

### Build
- The hev-socks5-tunnel source (2.21.0, with lwIP, yaml, hev-task-system and hev-socks5-core) is now committed in the repository instead of being a local nested checkout, so a fresh clone builds the Network Lab engine.

### API Lab: Postman connection (optional)
- Connect a Postman account with an API key (US or EU region) or browser sign-in (US region). Sign-in uses the system browser (Android: default browser with a private-use-scheme redirect; iOS: `ASWebAuthenticationSession`) and OAuth 2.1 with PKCE against Postman's remote MCP server. Neither route embeds a web view.
- Choose workspaces to sync. Sync imports collections, environments and workspace globals, only ever reads, keeps local changes, and marks conflicts and remote deletions instead of overwriting them.
- Publish one request back to Postman, as an update or a new request, after confirming the exact change. Only the changed fields are sent, and nothing is retried automatically.
- Credentials are kept in secure storage only, and are revoked and deleted on disconnect. Disconnecting can also remove that account's synced data.
- New opt-in backup scope, "Postman sync state", which never includes credentials. Search finds the Postman screen under "postman", "sync" and "workspace".

## 1.0.0 (build 1): first feature-complete build, not yet released

The first complete build of DevFriend. Real-device and iOS verification are still pending (`TESTING_REPORT.md`), and the release identity and signing are not configured (`KNOWN_LIMITATIONS.md`).

### App
- Home, Tools, Favorites and Settings shell, with light and dark themes and bundled Inter and JetBrains Mono fonts.
- Global search over every tool, with synonyms and suggestions. Favorites, recent tools and four customizable quick actions.
- Sessions screen with **Stop All**. Running sessions are checked against the native engines on launch and resume.
- Settings: units, permission status, storage usage by module, clear and reset, licences, about.
- Backup and restore as `.devfriend.zip`. The archive is versioned with checksums. Secrets are excluded, and sensitive scopes are opt-in. On restore you choose Keep both, Replace or Skip, and an interrupted restore is rolled back.

### Network Lab
- Speed test against a disclosed provider or custom endpoints, capped at 10 s / 25 MB per direction.
- Android simulation through a local VPN, per app:
  - Bandwidth caps, latency, jitter, loss.
  - Offline and intermittent modes.
  - Domain/IP blocking and DNS failure (Limited).
- Saved presets and a network monitor.

### Location Lab
- Android mock location, static and route playback, with speed, dwell time, accuracy, drift, jumps, feed pause and update interval.
- Route planner, geofence tester, saved places and routes, GPX/KML import and export.

### Device Lab
- Device overview with a source label on every value: storage, memory, battery, CPU and thermal, network, display, identifiers (Restricted where the OS blocks them).
- Developer settings shortcuts, installed apps and permissions, hardware tests, shareable device report.

### API Lab
- Postman v2.0/v2.1 import and v2.1 export, environments and globals, cURL and OpenAPI/Swagger import with review before saving.
- Request editor with all body modes, auth (Basic, Bearer, API key, OAuth 2.0 with PKCE), cookies, redirects and cancellation.
- Response viewer, collection runner, encrypted drafts, redacted history, response comparison.
- Native assertions and a sandboxed Postman-compatible script subset.

### UI Inspector
- Android floating toolbox: ruler, grid, colour picker, magnifier, reference overlay.
- Screenshot tools on both platforms: measure, sample colours, contrast checker, compare, annotate.

### Dev Toolkit
- 19 offline-first tools: JSON, QR, barcode, Base64, URL, JWT, UUID, hashing, regex, timestamps, diff, ping, DNS, TLS, calculators, units, image tools, OCR, snippets.

### Security and privacy
- No backend, account or telemetry. API data and snippets live in AES-encrypted Hive boxes. Secrets stay in Keystore/Keychain only.
- TLS validation is always on. There is no `HttpOverrides` and no accept-all certificate option. Imported content is never run automatically.
- Cloud backup and device transfer are disabled.
