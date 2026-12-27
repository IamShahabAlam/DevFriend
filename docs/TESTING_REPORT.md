# DevFriend: testing report

Test date: 2026-12-15, automated checks rerun 2026-12-18 after the Postman connection and the app id change, and 2026-12-26 after the UI and environments work. Environment: Windows 10, Flutter 3.38.7 / Dart 3.10.7, Android emulator `Pixel_8_API_36` (Android 16, x86_64). No physical device or macOS machine was available.

## Summary

| Check | Result |
|---|---|
| `flutter analyze` | No issues found (2026-12-26) |
| `flutter test` (whole project) | **802 passed, 0 failed** (2026-12-26, run as three parallel groups). It was 765 on 2026-12-18. |
| Android release APK (R8) | Built (78.5 MB, 2026-12-18) as `com.devcatstudios.devfriend`. Checked in the APK: the network engine library registers its natives on `com/devcatstudios/devfriend/network/HevTunnel` for all three ABIs, R8 kept that class, and no `com.example.devfriend` reference remains. |
| Emulator smoke test (release build) | Passed on 2026-12-26 (x86_64 APK, current app id): environment and variable create, autocomplete, typo fix, real request to a local server, save, search by path, restart, environment delete. No crash in logcat. Network simulation, mock location and the overlay were not repeated. |
| Real Android device | **Pending** |
| iOS build and device | **Pending** (needs macOS and Xcode) |

## Automated tests

All tests run without the internet: HTTP, DNS, TLS and ping tests use loopback servers on 127.0.0.1, and native engines are replaced by controllable fakes (`test/helpers/fake_engines.dart`). Widget tests run the real app (`pumpApp`) with Hive in a temporary directory.

| Area | Test files | What they cover |
|---|---|---|
| App foundation | `app/foundation_test.dart`, `app/routes_test.dart`, `app/backup_test.dart` | Registry and search, persistence across restart, encrypted boxes and key loss, shell navigation, theme, layout at 320 px / 200% text, every route registered, backup round trip, checksums, zip-slip and zip-bomb rejection, conflict modes, rollback. |
| Network Lab | 4 files in `features/network_lab/` | Draft validation and config mapping, speed-test runner against a loopback server, presets, session reconciliation ("never Running from saved state"), Stop All. |
| Location Lab | 4 files in `features/location_lab/` | Route maths (distance, interpolation, dwell, deviation), geofence enter/exit, GPX/KML parse/export including malformed files, screen flows. |
| Device Lab | 3 files in `features/device_lab/` | Field sources and Restricted values, report generation, app filtering, touch grid, tone generation, screens. |
| API Lab | 9 files in `features/api_lab/` | cURL and OpenAPI parsing, Postman fixtures, assertions, comparison, cookie jar, OAuth 2.0 (PKCE, refresh), the HTTP engine on real sockets (cancellation, timeout, redirects, size caps), runner, and 10 widget tests (import review and commit, a real request through the editor with history redaction, response tabs and masking, environment secrets kept out of Hive, encrypted drafts, runner confirmation, 320 px layouts). |
| API Lab: Postman connection | `postman_engines_test.dart`, `postman_service_test.dart`, `postman_widget_test.dart` (fakes in `postman_fakes.dart`) | REST transport pinned to the regional origin (no redirects, reads back off, writes never retried). MCP client: initialize, sessions, pagination, SSE, schema-checked arguments. OAuth: discovery, registration, PKCE S256, state, resource, exact redirect, cancel and denial. The service flows run over both transports: pull sync with exact values, conflicts and remote deletions never overwrite local work, confirmed single publish (a double tap writes once), offline/401/403/429/quota without lost drafts, ambiguous writes checked rather than duplicated, account isolation, disconnect and revoke. |
| API Lab: TLS | `tls_adapter_test.dart` | A real HTTPS server that omits its intermediate certificate: all body kinds, authorization, redirects, parallel requests, cancellation and recovery. Expired, mismatched, self-signed and unknown-issuer certificates stay refused. Host names with an underscore behind a wildcard certificate, including wrong names and swapped certificates. Issuer download limits. |
| API Lab: environments and rollback | `environment_flow_test.dart`, `variable_suggest_test.dart`, `rollback_test.dart` | Environment and variable create, edit, search, delete and persistence at 390 × 844, autocomplete and unresolved variables, 320 px / 200% text, history search, rollback of requests, collections and environments including secrets and conflicts. |
| API Lab scripts | 8 files in `features/api_lab/scripting/` (199 tests) | Language subset, built-ins, `pm` API, Chai assertions, unsupported-API detection, step/allocation/time budgets, isolate kill on runaway regex, sandbox escapes (`Function` constructor, `eval`, prototype pollution), variable templating. |
| UI Inspector | 5 files in `features/ui_inspector/` | Colour maths and WCAG contrast, colour history (50, deduplicated), annotation model, screenshot screens, overlay session lifecycle including Stop All and native interruption. |
| Dev Toolkit | 7 files in `features/dev_toolkit/` | Codecs, hashes, JWT, UUID, JSON, diff, regex, barcodes and check digits, time zones, exact calculators, units, DNS wire format, TLS against throwaway localhost certificates, image tools, snippets with secure storage, screens. |

### Defects found and fixed in the final pass

| Area | Problem | Fix |
|---|---|---|
| Analyzer | A leftover benchmark probe test used `print`. | Removed. It was not a test. |
| Script tests | 3 tests expected `instanceOf`/`closeTo` to be unsupported, but those chains had since been implemented. | The tests now use chains that are still unsupported (`sealed`, `frozen`, `respondTo`) and assert the current `Function`-constructor guard. |
| API Lab widget tests | `testWidgets` replaces `dart:io` HTTP with a mock that returns 400, so requests never reached the loopback server. | Real HTTP is restored inside these tests. |
| API Lab widget tests | Some taps landed off-screen, and one finder expected a unique `application/json` text. | Targets are scrolled into view first; the finder accepts the summary and header copies. |
| UI Inspector test | A test drained picked colours from two zones and deadlocked for 10 minutes. | It now waits for the event-driven drain. It also checks the colour source and that the native queue was emptied. |
| Release build | R8 failed on optional ML Kit script recognizers that are not bundled. | Added `android/app/proguard-rules.pro`. |
| Search | Network Lab was not findable for intermittent, domain-blocking or DNS-failure searches. | Added the NET-08..10 keywords and features to the registry. |

## Builds

| Build | Result |
|---|---|
| `flutter build apk --release --target-platform android-x64` | Built `app-release.apk` (77.7 MB, R8 minified, native network engine included). Signed with the **debug key** because release signing isn't configured. |
| Debug APK (all ABIs) | Built earlier in the project (about 180 MB). |
| iOS | **Not built.** No macOS machine. |

The first release build failed in R8 on optional ML Kit classes. It was fixed with `android/app/proguard-rules.pro` and then rebuilt successfully.

## Emulator checks

Release APK on `emulator-5554` (Pixel 8, Android 16, x86_64). This was a smoke test: launch, then open every module. All of it is emulator-verified, not device-verified.

Screenshots on this emulator come out blank (a known screencap issue with Impeller on emulator GPUs), so screens were checked through the accessibility tree (`uiautomator dump`).

| Check | Result |
|---|---|
| Install and cold start | Pass. Home renders the search, workspace card, quick actions, module cards and the four tabs. |
| Network Lab | Pass. The native engine loaded under R8 and reports **Setup required** ("Android asks once for permission…"), with Allow VPN, presets and caps. |
| Location Lab | Pass. Reports **Setup required** for mock location (DevFriend isn't the mock-location app yet), and shows the offline coordinate view because no tiles are configured. |
| Device Lab | Pass. Shows live values from the Kotlin bridge: model, Android 16 / API 36 / x86_64, battery, storage, RAM and network, each with its source. |
| API Lab | Pass. Empty state with Import, New request and Environments. |
| UI Inspector | Pass. The image workspace (ruler, picker, grid, magnifier, reference) opens. |
| Dev Toolkit | Pass. Global search for "json" finds and opens the JSON formatter. |
| Stability | No crash. The same process stayed up through the session, and logcat had no exceptions. |

Not done on the emulator in this pass: VPN consent and traffic shaping measurements, mock-location playback, overlay and MediaProjection flows. They are listed under real-device checks below.

## Pending: real-device checks

None of these can be done on an emulator in this environment. None has been claimed as passed.

| Area | Check |
|---|---|
| Network Lab | Measured throughput against caps (down and up), latency/jitter/loss on real Wi-Fi and cellular, per-app scope with two apps, offline and intermittent with a real app's retry, interaction with another VPN app, Private DNS strict mode, battery and thermal over a 30-minute session. |
| Location Lab | Mock location consumed by Google Maps and a test app, route playback with the screen off, fused vs GPS provider behaviour, Stop All and process death. |
| UI Inspector | Overlay over other apps, MediaProjection consent flow, picker accuracy on a known colour, behaviour with `FLAG_SECURE` apps, rotation. |
| Device Lab | Values against Settings → About on two vendors, camera, microphone, speaker and sensors on hardware. |
| API Lab | OAuth 2.0 PKCE with the system browser and loopback redirect against a real identity provider. Postman: browser sign-in (Android redirect to `com.devcatstudios.devfriend:/oauth2redirect/postman`, iOS `ASWebAuthenticationSession`), API-key connect in the US and EU regions, sync of a real workspace, one confirmed publish, disconnect and revoke. |
| Release identity | Install the `com.devcatstudios.devfriend` build. Start a Network Lab simulation, which confirms the renamed JNI class loads. Check that the mock-location and overlay services start under the new package. |
| Dev Toolkit | Camera QR/barcode scanning, OCR on photos, ICMP availability by vendor. |
| iOS | Build, launch, device bridge values, Not supported states, screenshot tools, Keychain persistence. |
