# DevFriend: technical decisions

Architecture decision records (ADRs). Each one gives the context, the decision, the alternatives considered and its status. "Pending approval" marks decisions the product owner still has to confirm. The master spec (§17.1) allows justified alternatives to its preferred choices.

---

## ADR-01: State, routing and DI: GetX instead of Riverpod + go_router

- **Context.** The spec prefers Riverpod and go_router. The project was set up from the team's GetX baseline (`starter_proj_getx`), which the team already uses in production.
- **Decision.** Keep GetX. Each screen has a `GetxController` and a `Bindings` class, with a `GetView` on top. Route names live in `PageNames`; each module registers its own `GetPage` list in `lib/routes/<module>_routes.dart`. App-wide services are permanent `GetxService`s registered in `InitBindings`.
- **Why.** The team already knows it, it matches the existing baseline, and it is one package for state, DI and routing. The spec's requirements (testability, no global mutable singletons in views, deterministic navigation) are met through bindings and constructor-injected engines.
- **Trade-off.** GetX is less strict about compile-time dependency checks than Riverpod. A routes test checks that every `PageNames` route and every registry tool route is registered.
- **Status.** Accepted.

## ADR-02: No backend, accounts or login

- **Context.** The baseline shipped a login flow, an `APIProvider` and an auth repository. The spec forbids a mandatory backend, account or remote database (§1.5).
- **Decision.** Remove the login, auth, API-provider and backend-config layers. All data is local.
- **Status.** Accepted. Connecting a user's own Postman account is optional and covered by ADR-14. It is not a DevFriend account.

## ADR-03: Removed the accept-all-certificates `HttpOverrides`

- **Context.** The baseline installed an `HttpOverrides` that accepted every TLS certificate.
- **Decision.** Removed. The spec forbids a global certificate bypass (§9.6, §13.3). TLS failures are shown as errors. The TLS checker captures an invalid certificate for display but always rejects it.
- **Status.** Accepted.

## ADR-04: Persistence: Hive CE, JSON maps, no generated adapters

- **Decision.** Use `hive_ce` and `hive_ce_flutter`, with the box names from spec §4.2 (`Boxes`).
  - Values are JSON-compatible maps with `id` (UUID v4), `schema`, `createdAt` and `updatedAt`, so there are no type adapters to keep stable.
  - Migrations happen in the repositories when records are read.
  - The baseline's `CacheField<T>` is kept but now backed by Hive (`app_settings` by default) instead of SharedPreferences.
- **Encryption.** These boxes are always AES-256 encrypted: every `api_*` box, `snippets` and the internal `import_journal`. The 32-byte key is generated with `Random.secure()` and kept in Keychain/Keystore (`flutter_secure_storage`, iOS `first_unlock_this_device`). Hive never stores the key.
- **Key loss.** If a box cannot be opened (e.g. the key is lost or the file is corrupt), it is reported as a `StorageIssue` with a recovery path. Nothing is erased silently.
- **Secrets.** Secret values go only to secure storage, under `devfriend.secret.<module>.<uuid>`. Records hold the reference and a masked hint.
- **Status.** Accepted.

## ADR-05: Fonts are bundled

- **Decision.** Bundle Inter (v4.1) and JetBrains Mono (v2.304) static TTFs under `assets/fonts/`, and register their OFL licences in the licence page. `google_fonts` was removed.
- **Why.** No network request at runtime, the app is fully offline, and there is no third-party font CDN.
- **Status.** Accepted.

## ADR-06: Native boundary: frozen Dart contracts and MethodChannel engines

- **Decision.** Each native capability is an abstract Dart class in `lib/domain/platform/contracts/`: `NetworkEngine`, `LocationEngine`, `DeviceSource` and `InspectorEngine`.
  - Production uses MethodChannel/EventChannel clients (`devfriend/<module>` and `devfriend/<module>/events`).
  - iOS uses `Unsupported*` engines for network, location and inspector, which report `notSupported` with a reason.
  - Tests use controllable fakes.
- **Contract rules.** Capabilities use the spec's vocabulary (Available, Setup required, Running, Limited, Not supported, Interrupted) and come from the native side. The UI never assumes them.
- **Sessions.** Network, location and inspector sessions are owned by native services. `SessionManager` reconciles them on startup and resume, and Stop All stops every one.
- **Status.** Accepted.

## ADR-07: Network simulation engine (Android)

- **Context.** `VpnService` creates a tunnel but does not forward packets. Shaping needs a user-space TCP/IP stack (§6.4).
- **Decision.**
  - **Tier 1:** offline and intermittent modes, using a blackhole tunnel with a packet pump.
  - **Tier 2:** the tunnel feeds a Kotlin packet pump, which applies shaping, latency, jitter, loss and blocking per packet. The pump connects over a socketpair to **hev-socks5-tunnel** (MIT, lwIP), which connects to a local SOCKS5 relay in Kotlin that uses protected sockets.
  - DNS is intercepted in the pump for domain blocking and DNS-failure modes.
  - DevFriend is excluded from the VPN by default, so its own controls and speed test stay reachable (the speed test is labeled as a baseline).
- **Honesty rule.** `support()` reports only what has been verified. Anything that doesn't work is reported as Limited or Not supported.
- **Status.** Implemented (tiers 1 and 2). `support()` reports domain blocking and DNS failure as **Limited** (encrypted DNS and cached addresses are not covered); the rest as Available once VPN consent is given. Limits: `KNOWN_LIMITATIONS.md`. Real-device throughput measurements are pending (`TESTING_REPORT.md`).

## ADR-08: API Lab scripts: a sandboxed JavaScript-subset interpreter in Dart

- **Context.** Spec §9.8 needs an isolated runtime with a narrow `pm` bridge, time and memory limits, and hard interruption. Bundling a native JavaScript engine would add a native dependency, and proving its isolation is harder.
- **Decision.**
  - Write a tree-walking interpreter in pure Dart for an ES2015 subset. It can only reach what is passed in: no file, network, timer or native access.
  - Budgets for steps, allocations, wall-clock time and output.
  - Each script runs in a separate isolate that is killed on timeout, so pathological regular expressions can't hang the app.
  - Imported scripts are never run on import. They are disabled per collection until the user consents. Unsupported APIs are found by static analysis and reported.
- **Trade-off.** This is not full Postman parity. Supported features and gaps are listed in the compatibility matrix.
- **Status.** Implemented and tested (199 tests: language, built-ins, `pm` API, budgets, isolate kill, sandbox escapes). **Pending approval** of the supported subset.

## ADR-09: Maps have no default tile provider

- **Decision.** `flutter_map` uses a tile URL template and attribution that the user configures in Settings. Without one, Location Lab shows the offline coordinate editor. DevFriend doesn't ship a hard-coded tile server, because that needs a provider agreement and usage policy.
- **Status.** **Pending approval:** the product owner may choose a licensed default provider.

## ADR-10: Speed-test provider

- **Decision.** Use a provider adapter.
  - On first run the user either chooses **Cloudflare speed test** (`speed.cloudflare.com`), which is disclosed as an external service with an estimate of the data used, or enters custom endpoints.
  - The app never calls an endpoint without asking first.
  - Runs are capped at 10 s and 25 MB per direction.
- **Status.** **Pending approval** of Cloudflare as the suggested default.

## ADR-11: Backup format `.devfriend.zip`

- **Decision.** The backup works at box level and is generic.
  - **Format.** `manifest.json` holds the format version, scopes, record counts and a SHA-256 for every data and file entry. Data is stored as `data/<box>.json`, plus optional `files/<fileRef>`.
  - **Reading.** Backups are read fully in memory and never extracted to disk. Paths are validated against zip-slip, and size, ratio and entry-count limits are enforced *during* decompression.
  - **What's left out.** Secret values, cookies and keys are never included. Location, drafts, history and saved files are opt-in, with a warning.
  - **Restore.** The user previews the result and picks Keep both (default), Replace or Skip. Keep both gives conflicting records new UUIDs and rewrites every reference to them.
  - **Rollback journal.** Before any write, the previous value of every key that will change is saved in the encrypted `import_journal` box. A restore that is interrupted is rolled back on the next launch.
- **Status.** Accepted.

## ADR-12: Platform floor

- **Decision.** Android minSdk 29 (Android 10), compile and target SDK 36. iOS 16.0. Portrait phone layouts that also work at 320 px wide and 200% text scale.
- **Status.** Accepted.

## ADR-13: Package visibility and permissions

- **Decision.** No `QUERY_ALL_PACKAGES`. Installed-app lists use the launcher-intent `<queries>` element, so they show only launcher-visible apps (documented in the app). Permissions are requested only when they are needed, and denial is handled on every screen. Cloud backup and device transfer are disabled (`data_extraction_rules.xml`, `allowBackup=false`).
- **Status.** Accepted.

## ADR-14: Optional Postman account connection

- **Context.** Users keep their collections in Postman and want them on the phone without exporting files. ADR-02 rules out a DevFriend account or backend. It does not rule out the user connecting their own account on a service they already use.
- **Decision.**
  - **Optional and user-started.** API Lab can connect to the user's Postman account. Nothing is contacted until the user connects, and file import keeps working without an account. DevFriend still has no backend and no account of its own.
  - **Two transports behind one interface** (`PostmanTransport`):
    - REST with a Postman API key, sent only to the documented origin of the chosen region (`api.postman.com` or `api.eu.postman.com`).
    - Postman's remote MCP server with browser sign-in, called as typed tool calls with no LLM involved. Only allow-listed tools are called. Read operations refuse a tool that is not annotated read-only.
  - **Browser sign-in follows the MCP authorization spec.** It uses protected resource metadata (RFC 9728), authorization server discovery with an issuer check, dynamic client registration as a public native client (RFC 7591), and authorization code with PKCE S256 in the system browser. The redirect is a private-use scheme (RFC 8252) equal to the app id. Requests carry the `resource` indicator (RFC 8707). No client secret is embedded, and the app never sees the password.
  - **Credentials** live only in secure storage (`devfriend.secret.api.<uuid>`). They are revoked where the server supports it and deleted on disconnect, and are never included in a backup.
  - **Sync only reads** and never overwrites a local change.
  - **Publishing** writes one request, once, for a one-shot approval bound to the account, destination, remote version and exact payload. An ambiguous outcome is checked before another attempt is offered.
  - The Postman clients use their own Dio instances (no shared cookie jar or interceptors, redirects not followed), separate from the API testing engine.
- **Consequences.** The Postman origins are fixed in `postman_cloud.dart`. That is the one place where an endpoint is part of the code, because it belongs to the service the user connects. Browser sign-in is US-region only (see `KNOWN_LIMITATIONS.md`).
- **Status.** Accepted.

## ADR-15: Back to the team's layer-first structure; no StatefulWidget or setState

- **Context.** The project started from the team's `starter_proj_getx` layout (commit `init`): `lib/app/{config,service,utils}`, `lib/data/{models,providers,repositories}`, `lib/presentation/<module>/`, `lib/routes/`. The `phase1` commit removed that layout and moved everything to a feature-first one (`lib/core/`, `lib/features/<module>/`). ADR-02 and ADR-03 justified dropping the backend-only parts (login, `APIProvider`, TLS override, SharedPreferences). Nothing justified changing the folder layout; it was done to give each module one folder during the parallel build, and was never put up for approval. The team rule of GetX-only state (no StatefulWidget, no setState) was not written in `CLAUDE.md`, and 35 StatefulWidgets, 72 setState calls and 8 StatefulBuilders crept in.
- **Decision.**
  - Return to the team's layer-first layout and add a domain layer. Modules stay grouped inside each layer.
    - `lib/domain/<module>/`: pure Dart logic and models; `lib/domain/platform/`: the native contracts and the capability vocabulary. No Flutter, GetX, Hive or Dio imports.
    - `lib/data/repositories/<module>/` (Hive), `lib/data/providers/` (platform channels, HTTP/OAuth/MCP clients), `lib/data/services/<module>/` (long-lived GetxServices that own sessions and orchestrate engines and repositories).
    - `lib/presentation/<module>/` and `lib/presentation/general/` (shell, home, settings, init bindings): controllers, bindings, views, widgets and global-search providers.
    - `lib/routes/`, `lib/app/config/`, `lib/app/service/{getx_service,service_handler}/`, `lib/app/utils/{custom_functions,custom_widgets}/`, as in the starter.
  - All UI state is GetX. Widget-local state uses `DfLocal<C>` (`lib/app/utils/custom_widgets/df_local.dart`), a GetBuilder with a controller owned by the widget: `onInit` on mount, `onClose` on unmount, `didUpdate` for new parent values. Routed screens use `GetView` with a Binding.
  - The starter parts that ADR-02/03/05 removed stay removed; the app still has no backend.
- **Verification.** The move was done by script (`git mv` plus import rewriting) with no code changes. `flutter analyze` was clean and all 765 tests passed before and after each step.
- **Status.** Accepted.

## ADR-16: Android's trust manager completes certificate chains for API Lab

- **Context.** Dart on Android trusts only `/system/etc/security/cacerts`. It does not read the updatable root store of Android 14+ and does not fetch an intermediate certificate the server left out, so requests failed with `CERTIFICATE_VERIFY_FAILED: unable to get local issuer certificate` on servers that work in a browser.
- **Decision.** `TlsTrustAdapter` is the transport of every API Lab client. Only when a handshake fails because the issuer is unknown, `TlsTrustBridge` reads the presented chain (the handshake is always aborted) and Android's trust manager validates it, if needed with issuers downloaded from the address in the certificate. The validated issuers are added for that origin only, in memory, for 30 minutes, and Dart connects again with full verification of chain, host name and dates.
- **Underscores in host names.** Dart's TLS library (BoringSSL) never matches a wildcard certificate with a host name that has an underscore, unlike browsers and curl. Only for such hosts, after the same check by Android's trust manager, the certificate's DNS names are compared with the host by the usual rule (`*` stands for exactly one leftmost label). `badCertificateCallback` then accepts only the byte-identical certificate that was validated, for that host and port, within its validity dates.
- **Consequences.** No other host has a certificate callback. The failed handshake happens before the request, so nothing is sent twice. Issuer downloads use plain HTTP, as CAs publish them, and are limited to public addresses, port 80, 64 KB and no redirects. iOS is unchanged: Dart verifies there with the Security framework.
- **Status.** Accepted.

## Open items for the product owner

1. Release signing: create the upload keystore and `android/key.properties`, and the Apple team and App ID. The identifier `com.devcatstudios.devfriend` is set on both platforms. Keys are never committed. See `RELEASE_CHECKLIST.md`.
2. Speed-test default provider (ADR-10).
3. Map tile provider (ADR-09).
4. Script-runtime scope (ADR-08).
5. External endpoints offered in Dev Toolkit (DNS resolver presets) and Device Lab (public-IP lookup). All are user-triggered and disclosed before use.
6. Play Store policy declarations for VpnService and the location, media-projection and special-use foreground services (draft answers in `RELEASE_CHECKLIST.md`).
