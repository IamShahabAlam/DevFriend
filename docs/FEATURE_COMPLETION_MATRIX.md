# DevFriend: feature completion matrix

Every feature ID in the master spec (`coverage.json`, 86 features), its status in this build, and the evidence. Test paths are relative to `test/`.

## Status key

| Status | Meaning |
|---|---|
| **Done** | Implemented to the spec and covered by automated tests. |
| **Done (Android)** | Implemented through a native Android engine. Automated tests cover the Dart side against fake engines. The native behaviour still needs a real-device check (see `TESTING_REPORT.md`). On iOS the screen shows an honest **Not supported** state with the reason. |
| **Limited** | Implemented, with a platform limit the app states in the UI. The reason is in `KNOWN_LIMITATIONS.md`. |
| **Later** | Out of R1 scope in the spec. Not implemented; documented as future scope. |

**Summary:** 84 of 86 features are implemented (some Android-only, some Limited). LOC-14 and API-16 are "Later" in the spec. No feature uses simulated results.

## Network Lab

| ID | Feature | Status | Evidence / notes |
|---|---|---|---|
| NET-01 | Speed test | Done | `features/network_lab/speed_test_runner_test.dart` (loopback server). The provider must be chosen before the first run (ADR-10). Capped at 10 s / 25 MB per direction. |
| NET-02 | Bandwidth controller | Done (Android) | Kotlin `Shaper.kt` (token bucket per direction) and `PacketPump.kt`; Dart `net_logic_test.dart`, `network_lab_widget_test.dart`. |
| NET-03 | Selected-app scope | Done (Android) | `VpnService.Builder.addAllowedApplication` in `DfVpnService.kt`; app picker shows only launcher-visible apps (no `QUERY_ALL_PACKAGES`). |
| NET-04 | Connected but offline | Done (Android) | Blackhole policy in `Policy.kt` (drops TCP/UDP/DNS/ICMP of scoped apps). |
| NET-05 | Latency control | Done (Android) | Per-packet delay queue in `PacketPump.kt`. |
| NET-06 | Loss and jitter | Done (Android) | Per-direction loss and bounded jitter in `PacketPump.kt`. |
| NET-07 | Saved presets | Done | `net_repositories_test.dart` (create/edit/duplicate/delete, survive restart, never auto-start). |
| NET-08 | Intermittent connectivity | Done (Android) | Monotonic-clock phase timeline in `Policy.kt`; draft validation in `net_logic_test.dart`. |
| NET-09 | Domain/IP blocking | Limited (Android) | `DnsHandler.kt` answers NXDOMAIN for blocked names and drops learned/explicit IPs. Does not cover encrypted DNS or cached addresses (the reason is shown in the UI). |
| NET-10 | DNS failure | Limited (Android) | `DnsHandler.kt`: timeout, SERVFAIL, NXDOMAIN for plain DNS. Private DNS (DoT) and DoH paths are reported as not covered. |
| NET-11 | Connection switching | Done | Monitor observes transport changes (connectivity_plus) and opens system settings. No fake radio toggles. |
| NET-12 | Network monitor | Done | `network_lab_widget_test.dart`; session counters come from the engine's events, never from saved state. |

## Location Lab

| ID | Feature | Status | Evidence / notes |
|---|---|---|---|
| LOC-01 | Static mock location | Done (Android) | `MockLocationService` (foreground service, `LocationManager` test providers plus fused mock mode). Needs DevFriend selected as the mock location app; the UI shows Setup required until then. |
| LOC-02 | Location selection | Done | Map pin (user-configured tiles, ADR-09), coordinates, current location, saved places. Address search is not offered because no geocoding provider is configured (stated in the UI). |
| LOC-03 | Route simulator | Done (Android) | Native route playback; `geo_route_math_test.dart` covers interpolation. iOS: preview and GPX export only. |
| LOC-04 | Speed control | Done | Presets and custom speed, changed live through `setSpeed`; `location_lab_widget_test.dart`. |
| LOC-05 | Waypoints and stops | Done | Add, reorder, edit, remove, dwell time; `geo_route_math_test.dart`. |
| LOC-06 | Route save, recording, replay | Done | Saved and recorded routes with original timing; `location_lab_widget_test.dart`. |
| LOC-07 | Geofence tester | Done | `geofence_test.dart` (enter/exit prediction, boundary distance). |
| LOC-08 | GPS accuracy | Done (Android) | Accuracy, altitude and bearing fields in `MockFix`/`RoutePlayback`. |
| LOC-09 | Drift, jumps and signal loss | Done (Android) | Seeded drift radius, `jumpTo`, `pauseFeed` (shown as "feed paused", which is distinct from GPS off). |
| LOC-10 | Route deviation | Done | Reroute through an added waypoint or an alternate drawn path; `geo_route_math_test.dart`. |
| LOC-11 | Update interval | Done | Configured interval and the interval observed from engine events, shown side by side. |
| LOC-12 | GPX/KML import/export | Done | `gpx_kml_test.dart` (points, tracks, timestamps, altitude, malformed input). |
| LOC-13 | Favorites and history | Done | Saved places, routes and geofences in Hive; `location_lab_widget_test.dart`. |
| LOC-14 | Multi-device simulation | Later | Spec: "no central controller in R1". Each device runs its own independent session. |

## Device Lab

| ID | Feature | Status | Evidence / notes |
|---|---|---|---|
| DEV-01 | Device overview | Done | Every value carries its source (`FieldSource`); `device_data_test.dart`, `device_lab_widget_test.dart`. |
| DEV-02 | Developer settings | Done | Shortcuts to Developer options and debugging settings, with status where readable (`dev_shortcuts.dart`). |
| DEV-03 | Storage | Done | Total, used and available, with source and units. |
| DEV-04 | Memory | Done | System RAM and availability separate from app memory. |
| DEV-05 | Battery | Done | Charge, charging, power saving, temperature and health where exposed; health % is never inferred. |
| DEV-06 | CPU and thermal | Done | ABIs, core count, thermal status. No fabricated live system CPU. |
| DEV-07 | Network details | Done | Interfaces, DNS, gateway, SSID where permitted; public-IP lookup is opt-in and disclosed (`public_ip_service.dart`). |
| DEV-08 | Device identifiers | Limited | IMEI, MAC and serial are shown as **Restricted** because Android 10+ blocks them for ordinary apps. |
| DEV-09 | Display | Done | Resolution, logical size, density, refresh rate, orientation, font scale. |
| DEV-10 | Installed apps | Done (Android) | Launcher-visible apps only (no `QUERY_ALL_PACKAGES`); search and open App info. iOS: Not supported (no public API). |
| DEV-11 | Permissions | Done | DevFriend's own permission status plus the public permission info of visible apps; opens OS settings. |
| DEV-12 | Hardware diagnostics | Done | Touch grid, display colours, camera, microphone, speaker tone (`wav_tone.dart`), sensors; all with consent. |
| DEV-13 | System updates | Done | OS version, security patch and a shortcut to the update settings; no fake update check. |
| DEV-14 | Device report | Done | `device_report.dart`: timestamped report with copy and share; `device_logic_test.dart`. |

## API Lab

| ID | Feature | Status | Evidence / notes |
|---|---|---|---|
| API-01 | Postman import/export | Done | v2.0/v2.1 import and v2.1 export; fixtures in `features/api_lab/fixtures/postman`; `api_lab_widget_test.dart` (import preview and commit). Optional Postman account connection (ADR-14): API key or browser sign-in, workspace pull sync with conflict marking, confirmed single-request publish; `postman_service_test.dart`, `postman_engines_test.dart` (REST and MCP transports, OAuth discovery/PKCE/redirect checks), `postman_widget_test.dart`. Browser sign-in against the real Postman service is a pending device check. |
| API-02 | Environments and globals | Done | Import, active environment; secret values go to secure storage only (`api_lab_widget_test.dart`: "environment secrets are masked…"). Environments and workspace globals also arrive through Postman sync. |
| API-03 | Bulk import / portable backup | Done | Multi-file and ZIP import through `SafeZip`; `.devfriend.zip` backup in `app/backup_test.dart`. |
| API-04 | Alternative imports | Done | `curl_test.dart`, `openapi_test.dart` (OpenAPI 3.0/3.1, Swagger 2.0, safe YAML, cyclic refs). Every import is reviewed before saving. |
| API-05 | Collection workspace | Done | Nested folders, move, reorder, search, favorites, recents (`api_workspace.dart`). |
| API-06 | Variable resolution | Done | All scopes with source inspection; `variable_template_test.dart`. |
| API-07 | Request editor | Done | Methods, params, ordered duplicate headers, body modes, cookies, timeout, redirects; `api_lab_widget_test.dart` (real request to a loopback server). |
| API-08 | Authentication | Done | None, inherited, Basic, Bearer, API key, OAuth 2.0 (client credentials, auth code + PKCE, refresh); `oauth2_test.dart`. Unsupported imported auth (e.g. Digest) is flagged, never silently dropped. |
| API-09 | Execute and cancel | Done | `http_engine_test.dart`: real sockets, cancellation, timeout, TLS validation always on, progress. |
| API-10 | Response viewer | Done | Pretty/raw/tree, search, headers with masking, cookies, tests, details; HTML is never rendered or run. |
| API-11 | Scripts and assertions | Limited | Native assertion builder (`assertions_test.dart`) plus a sandboxed Postman-compatible JS subset (199 tests in `features/api_lab/scripting/`). Unsupported APIs are detected and reported, and imported scripts stay disabled until consent. Not full Postman parity (ADR-08). |
| API-12 | Collection runner | Done | `runner_test.dart`; confirmation lists the count, hosts and non-idempotent methods before anything runs. |
| API-13 | History, drafts, favorites | Done | Encrypted drafts restored on reopen; history redacts secrets (`token=REDACTED`); bounded at 200 entries or 30 days. |
| API-14 | Response comparison | Done | `compare_test.dart` (text and JSON structure, explicit array-order mode). |
| API-15 | Request sharing | Done | v2.1 export, sanitized cURL, explicit save/share of responses. |
| API-16 | Advanced protocols and runtime parity | Later | WebSocket, gRPC and GraphQL subscriptions are not implemented. Plain GraphQL over HTTP works as a normal POST. |

## UI Inspector

| ID | Feature | Status | Evidence / notes |
|---|---|---|---|
| UI-01 | Floating toolbox | Done (Android) | `OverlayService.kt` (movable launcher, tool switcher, minimize, Stop); session tests in `screens_widget_test.dart`. iOS: Not supported. |
| UI-02 | Pixel ruler | Done | Screenshot mode on both platforms (`logic_test.dart`); live overlay on Android. |
| UI-03 | Colour picker | Done | HEX/RGB/HSL, zoom, last 50 colours, palette (`color_math_test.dart`, `color_store_test.dart`); live sampling uses MediaProjection on Android. |
| UI-04 | Alignment grid | Done | Rows, columns, guides, centre lines, opacity, snap. |
| UI-05 | Magnifier | Done | Screenshot zoom on both; live capture on Android with consent. |
| UI-06 | Contrast checker | Done | WCAG 2.x ratio and AA/AAA thresholds (`color_math_test.dart`). |
| UI-07 | Reference overlay | Done | Position, scale and opacity over a screenshot; live on Android. |
| UI-08 | Screenshot comparison | Done | Side by side, wipe slider, pixel difference computed off the UI isolate. |
| UI-09 | Screenshot annotation | Done | Arrows, rectangles, highlights, labels, blur/redaction, undo/redo, flattened export. |
| UI-10 | Touch visualization | Done (Android) | Opens the system "Show taps" developer setting with instructions; no touch recording. |
| UI-11 | Display testing shortcuts | Done | Font scale, display size, dark mode, orientation guidance and settings (`settings_guides.dart`). |

## Dev Toolkit

| ID | Feature | Status | Evidence / notes |
|---|---|---|---|
| KIT-01 | JSON formatter and validator | Done | `json_diff_regex_test.dart` (line/column errors, tree, search). |
| KIT-02 | QR generator and scanner | Done | Generate, export PNG, scan by camera or image; decoded text is previewed before opening (`barcode_time_math_test.dart`). |
| KIT-03 | Barcode generator and validator | Done | EAN-13/8, UPC-A, Code 128, Code 39 with check-digit validation. |
| KIT-04 | Base64 | Done | Standard and URL-safe, padding, files; `codec_hash_jwt_test.dart`. |
| KIT-05 | URL encode/decode | Done | Component and full-URL modes, Unicode. |
| KIT-06 | JWT inspector | Done | Decodes and shows time claims; states clearly that decoding is not verification. |
| KIT-07 | UUID generator | Done | v4 from a secure RNG, batch 1–1,000. |
| KIT-08 | File hash | Done | SHA-256 default, SHA-512, MD5/SHA-1 with a legacy warning, streamed off the UI isolate, compare to expected. |
| KIT-09 | Regex tester | Done | Flags, groups, replace preview, syntax errors, catastrophic-pattern guard. |
| KIT-10 | Date and timestamp converter | Done | Unix s/ms, ISO 8601, IANA time zones, DST ambiguity. |
| KIT-11 | Text and file comparison | Done | Unified and side-by-side diff, whitespace toggle, hash for binary files. |
| KIT-12 | Connectivity / ping | Done | TCP connect timing, labelled as such; ICMP only where the OS permits it, labelled separately (`net_tools_test.dart`, loopback servers). |
| KIT-13 | DNS lookup | Done | Wire-format queries (A/AAAA/CNAME/MX/TXT) to a disclosed resolver, TTLs, timeouts. |
| KIT-14 | TLS certificate checker | Done | Real handshake, chain, hostname and trust status, expiry days; tested with throwaway localhost certificates. Never bypasses validation. |
| KIT-15 | Tax/discount/percentage | Done | Exact decimal arithmetic (`rational.dart`). |
| KIT-16 | Unit converter | Done | Storage (decimal and binary), length, speed, temperature, time. |
| KIT-17 | Image utilities | Limited | Resize, compress, convert JPEG/PNG off the UI isolate (`image_tools_test.dart`). WebP can be read but not written (no encoder in `package:image`). |
| KIT-18 | OCR | Limited | On-device ML Kit, Latin script only (other scripts are not bundled). Nothing is uploaded. |
| KIT-19 | Snippet library | Done | Tags, search, export; secret snippets use secure storage (`snippets_test.dart`). |

## App-wide (APP)

| ID | Feature | Status | Evidence |
|---|---|---|---|
| APP-01 | Home and shell | Done | `app/foundation_test.dart` |
| APP-02 | Global search | Done | `app/foundation_test.dart` (synonyms, no-results suggestions) |
| APP-03 | Favorites, recents, quick actions | Done | `app/foundation_test.dart` (persist across restart) |
| APP-04 | Settings (theme, units, permissions, storage, about, licences) | Done | `app/foundation_test.dart` |
| APP-05 | Sessions and Stop All | Done | Session tests in each module; reconciled with the engines on launch and resume |
| APP-06 | Backup and restore (`.devfriend.zip`) | Done | `app/backup_test.dart` (checksums, zip-slip, zip bomb, Keep both/Replace/Skip, rollback) |
| — | Every route registered | Done | `app/routes_test.dart` |
