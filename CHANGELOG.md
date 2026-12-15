# Changelog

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
