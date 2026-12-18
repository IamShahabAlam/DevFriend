# DevFriend

DevFriend is an everyday development and testing companion for Android and iOS phones. It is one local-first app with six tool labs:

| Module | What it does |
|---|---|
| **Network Lab** | Speed test, network monitor and saved profiles. On Android it also simulates network conditions per app through a local VPN: bandwidth caps, latency, jitter, loss, offline, intermittent, and domain or DNS failure. |
| **Location Lab** | Mock GPS (static and route playback, Android), route simulator, geofence tester, saved places and routes, GPX/KML import and export. |
| **Device Lab** | Device overview with a source label on every value, developer settings shortcuts, hardware tests, apps and permissions, shareable diagnostic report. |
| **API Lab** | A mobile HTTP client compatible with Postman. Imports Postman v2.0/v2.1, cURL and OpenAPI/Swagger, or optionally connects to your Postman account to sync workspaces and publish single requests back. Has environments, variables, auth (including OAuth 2.0 with PKCE), a response viewer, collection runner, history, response comparison, native assertions and sandboxed scripts. |
| **UI Inspector** | Floating toolbox over other apps on Android (ruler, grid, colour picker, magnifier). Screenshot tools on both platforms: measure, sample colours, reference overlay, contrast checker, compare, annotate. |
| **Dev Toolkit** | 19 offline-first utilities: JSON, Base64, URL, regex, diff, QR, barcode, JWT, UUID, hashing, time zones, calculators, unit converter, ping, DNS, TLS, image tools, OCR and snippets. |

There is no DevFriend backend, account or telemetry. Connecting your own Postman account is optional (ADR-14). Data stays on the device, in Hive (encrypted boxes for sensitive data) and in the OS secure storage. The app contacts the network only when you run something that needs it, and tells you which host it will contact.

## Requirements

| | |
|---|---|
| Flutter / Dart | 3.38.x stable / ^3.10.7 |
| Android | minSdk 29 (Android 10), target and compile SDK 36, NDK (CMake 3.22.1) for the network engine |
| iOS | 16.0+ (building needs macOS and Xcode) |

## Getting started

```bash
flutter pub get
flutter analyze        # must report "No issues found!"
flutter test           # unit, widget and integration-style tests
flutter run            # Android device or emulator, or iOS on macOS
```

The first Android build compiles the native network engine (hev-socks5-tunnel) for arm64-v8a, armeabi-v7a and x86_64, which takes a few minutes. Its source, with its submodules, is vendored in `android/app/src/main/jni/hev-socks5-tunnel/`, so a plain clone builds.

**Release builds.** The app id is `com.devcatstudios.devfriend` on Android and iOS. To sign Android releases, copy `android/key.properties.example` to `android/key.properties` and point it at the upload keystore. Without that file, release builds use the debug key. See `docs/RELEASE_CHECKLIST.md`.

## Architecture

```text
lib/
  main.dart                 boots InitBindings, then GetMaterialApp (theme, routes)
  app/
    bindings/               InitBindings: Hive, stores, sessions, search, backup, native engines, module services
    routes/                 PageNames (all route names) + appRoutes() (core + per-module GetPages)
    registry/               ToolRegistry: modules, tools, keywords (search, favorites, quick actions)
    stores/                 SettingsStore, ToolUsageStore (CacheField-backed)
    backup/                 .devfriend.zip codec, planner (conflicts and id remapping), journaled restore
    navigation.dart         AppNav, SearchService/SearchProvider
    data_events.dart        "data changed" stream (restore, delete, reset) and the fileRef convention
  core/
    theme/                  design tokens (light/dark, module accents), Material 3 theme
    storage/                HiveService (box names, AES key in secure storage), CacheField, SecureStore
    platform/               capability vocabulary, native contracts, MethodChannel engines
    sessions/               SessionManager: reconcile, Stop, Stop All
    widgets/                shared Df* components (page, cards, banners, empty states, I/O helpers)
    utils/                  Format, Ids (UUID v4), SafeZip
  features/
    shell, home, tools, favorites, sessions, settings
    network_lab, location_lab, device_lab, api_lab, ui_inspector, dev_toolkit
      <module>_routes.dart  GetPages + register<Module>Services()
      logic/                pure Dart (parsers, maths, engines), unit-tested
      data/                 repositories over Hive
      *_view.dart           Controller + Binding + GetView
android/app/src/main/kotlin/com/devcatstudios/devfriend/
  network/                  VpnService engine (packet pump, shaper, DNS, SOCKS5 relay, hev JNI)
  location/                 mock-location foreground service and route playback
  device/                   device information bridge
  inspector/                overlay service and MediaProjection capture
android/app/src/main/jni/   hev-socks5-tunnel (MIT) + CMake build
ios/Runner/AppDelegate.swift  iOS device bridge
```

Layers: **View → Controller → repository / service / engine**. Views never call Hive, dio or platform channels directly.

**Native contracts.** The contracts are abstract Dart classes (`lib/core/platform/contracts/`). On Android they are implemented by Kotlin plugins over `devfriend/<module>` method and event channels. On iOS, simulation features use `Unsupported*` engines that report **Not supported** with a reason. Tests use fakes (`test/helpers/fake_engines.dart`).

**Capabilities.** Every capability uses one vocabulary: Available, Setup required, Running, Limited, Not supported, Interrupted. The status comes from the engine, never from assumptions. Sessions (network, location, inspector) are owned by native services and reconciled on launch and resume. **Stop All** stops every session.

### Adding a feature

1. Add a route constant to `PageNames`, and to `PageNames.all`.
2. Build the screen in `lib/features/<module>/`: controller, binding and `GetView`. Put the logic in `logic/` with unit tests.
3. Register the `GetPage` in `<module>_routes.dart`. Add a `ToolRegistry` entry if users should be able to find it in search.
4. Persist data as JSON records (`id`, `schema`, timestamps) in a `Boxes` box through a repository. Keep secrets in `HiveService.to.secure` and store only the reference in the record.
5. Add tests. `test/app/routes_test.dart` fails if a route isn't registered.

## Data and privacy

- **Hive CE.** API data and snippets are AES-256 encrypted. The key is generated randomly and kept in Keychain/Keystore.
- **Retention.** Recent tools 20, speed tests 100, colours 50, API history 200 or 30 days, runner summaries 20.
- **Settings → Storage.** Shows usage by module, and lets you clear history, delete a module's data, or reset everything (running sessions are stopped first).
- **Settings → Backup & restore.** Saves or restores a versioned `.devfriend.zip` with checksums. Secret values, cookies and keys are never included; sensitive scopes are opt-in. You choose Keep both, Replace or Skip for items that already exist, and an interrupted restore is rolled back.
- **No cloud backup.** Cloud backup and device-transfer are disabled. There is no telemetry or crash upload.
- **Postman (optional).** The API key or sign-in tokens live only in secure storage, go only to Postman's documented origin for the chosen region, and are revoked and deleted on disconnect. Sync only reads, and a request is written back only after you confirm the exact change. Postman sync state is an opt-in backup scope, and credentials are never backed up.

## Documentation

All in `docs/`.

| File | Contents |
|---|---|
| `IMPLEMENTATION_PLAN.md` | Phases and definition of done |
| `TECHNICAL_DECISIONS.md` | Architecture decisions and open approvals |
| `FEATURE_COMPLETION_MATRIX.md` | Status of every spec feature ID |
| `DEVELOPMENT_PROGRESS.md` | Progress log |
| `TESTING_REPORT.md` | Test results, emulator checks, pending device tests |
| `KNOWN_LIMITATIONS.md` | Platform limits and open items |
| `RELEASE_CHECKLIST.md` | App id, signing, store declarations |
| `CHANGELOG.md` | Release notes |

## Third-party notices

Bundled fonts: Inter and JetBrains Mono (SIL OFL 1.1). The Android network engine uses hev-socks5-tunnel (MIT) with lwIP (BSD) and hev-task-system (MIT). Dart packages are listed in `pubspec.yaml`. All licences are shown in **Settings → Licences**.
