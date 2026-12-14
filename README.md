# DevFriend

Flutter + GetX app. Its architecture comes from the `starter_proj_getx` baseline, which was itself taken from a production app.

| | |
|---|---|
| Flutter / Dart | 3.38.x (stable) / ^3.10.7 |
| State, routing, DI | GetX |
| HTTP | `http`, wrapped by `APIProvider` |
| Local storage | SharedPreferences (via `CacheField` stores); Hive for the encrypted offline response cache |
| Platforms | Android & iOS (portrait). Other platform folders are kept but not targeted. |

## Getting started

```bash
flutter pub get
flutter analyze        # must stay at "No issues found!"
flutter test           # unit + app smoke tests
flutter run
```

Before the first real API call, fill in:

1. `lib/app/config/app_client_config.dart`: `baseUrl` (and `stageBaseUrl` if there is one).
2. `lib/data/providers/api_endpoints.dart`: at least `loginUrl` / `logoutUrl`.
3. `LoginController.login()`: map the backend's login response (token / userId / profile keys).
4. `ApiUtility.requestHeaders()`: the backend's auth header names.
5. `assets/images/app_logo.png`: the project logo.

Versioning: bump `version:` in `pubspec.yaml` and keep `AppStrings.kappVersionWithDate` / `kappBuildNumber` in sync.
Put `beta` or `stage` in `kappVersionWithDate` to show the corner banner.

## Architecture

```
lib/
├── main.dart                     # awaits InitBindings, sets ErrorWidget.builder, runs GetMaterialApp
├── app/
│   ├── config/                   # app-wide constants: strings, client config (URLs), cache keys, assets,
│   │                             # colors / color schemes / text styles / paddings / radius / shadows,
│   │                             # app_size_config (responsive helpers w, h, .ph/.pw, .sp), response-cache config
│   ├── service/
│   │   ├── getx_service/         # long-lived services
│   │   │   ├── storage_service.dart        # SharedPreferences wrapper (StorageService.to)
│   │   │   ├── network_service.dart        # connectivity listener (GetXNetworkManager.to)
│   │   │   ├── response_cache_service.dart # encrypted offline GET cache (Hive)
│   │   │   ├── theme_manager.dart          # light/dark ThemeData from a seed color
│   │   │   ├── app_dev_mode_service.dart   # hidden Developer Mode: in-app API log, copy as cURL
│   │   │   └── developer_mode_service.dart # detects Android developer options (for blocking)
│   │   ├── service_handler/      # "stores": reactive state backed by prefs (CacheField)
│   │   │   ├── user_store.dart   # profile, loginId, token, isLoggedIn
│   │   │   ├── urls_store.dart   # runtime api url (falls back to AppClientConfig.baseUrl)
│   │   │   └── theme_store.dart  # dark mode + theme color
│   │   └── migration/            # prefs key migration helper
│   └── utils/
│       ├── api_utility/          # headers, status-code → message, cURL generators, controllersCatch
│       ├── custom_functions/     # Dialogs (app_alerts), Functions, DateTimeFunctions, PickFiles, Logger
│       ├── custom_widgets/       # reusable widgets (CommonText, CustomTextField, GradeBtn, CustomAppBar, …)
│       ├── mixins/               # OfflineAware (refetch on reconnect)
│       └── utils.dart            # asset path helpers
├── data/
│   ├── models/
│   ├── providers/
│   │   ├── api_provider.dart     # THE http layer: retry, failure classification, offline cache, dev logging
│   │   ├── connection_provider.dart # internet / server reachability probes
│   │   └── api_endpoints.dart    # endpoint paths grouped per module
│   └── repositories/             # one repo per module, calls APIProvider, returns http.Response
├── presentation/
│   └── general/
│       ├── init_bindings/        # app-wide DI (order matters!)
│       ├── splash/               # routes to dashboard or login based on UserStore.isLoggedIn
│       ├── auth_views/login/
│       └── dashboard/            # home placeholder (theme toggle + logout)
└── routes/
    ├── app_pages.dart            # PageNames (route name constants)
    └── app_routes.dart           # GetPage list
```

**Data flow:** `View → Controller → Repository → APIProvider → http`.
Views never call repositories. Repositories never touch the UI (APIProvider's toasts are the only exception).

## Adding a feature (the pattern)

```
lib/presentation/<module>/<feature>/
    <feature>_controller.dart   // GetxController + <Feature>Binding at the bottom of the file
    <feature>_view.dart         // GetView<FeatureController>
    components/                 // widgets used only by this feature
lib/data/repositories/<module>/<feature>_repo.dart
lib/data/models/<module>/<model>.dart   // fromJson/toJson models
```

1. Add the endpoint to `ApiEndPoint` (one private class per module, exposed through a static getter).
2. Create the repo method: `APIProvider.instance.request(endpoint: ..., method: ..., bodyMap: ...)`.
3. In the controller, call the repo and check `response.statusCode == 200`. Wrap the call in `try/catch` and call
   `ApiUtility.controllersCatch(e, methodName: '...')` in the catch block.
4. Add a `PageNames` constant and a `GetPage` (with its binding) in `app_routes.dart`.
5. If the feature caches anything, add a key to `AppCache` and a `CacheField` to a store.
   For a new store: register it in `InitBindings` and clear it in `AuthRepo.clearSession()`.
6. Add tests: unit tests for pure logic, and extend `test/app_smoke_test.dart` if the feature changes startup or routing.

### Conventions

- Strings shown to the user go in `AppStrings`. Asset names go in `AppAssets`. Never hard-code URLs.
- Use `Logger.logs(...)` instead of `print`. It only logs in debug builds.
- Handle back navigation with `PopScope`. `WillPopScope` is deprecated and breaks Android predictive back.
- Check `context.mounted` before using a `BuildContext` after an `await`.
- Every public function has explicit parameter and return types. The analyzer enforces this (`strict_top_level_inference`).
- `CustomAppBar`: pass one button as `action`, or several as `actions` (each gets its own slot).

## Caching with `CacheField`

Each cached value is one line in a store. It keeps the SharedPreferences key and a reactive variable in sync:

```dart
final token = CacheField<String>(AppCache.user.token, '');   // key, default

token.value          // read (inside Obx() the widget rebuilds when it changes)
token.save('abc')    // update the variable + the cache
token.delete()       // remove from cache, back to the default
```

String, bool, int and `List<String>` are stored natively. A `Map` (or anything else) is stored as JSON.
Rules: the default is never `null`, and a Map is replaced with `save({...old, 'k': v})`, never mutated in place.
`test/cache_field_test.dart` has runnable examples.

## APIProvider cheat sheet

| `authHeaders` | Effect |
|---|---|
| `null` (default) | `ApiUtility.requestHeaders()` (authenticated) |
| `{}` | no headers |
| `{...}` | exactly these headers |

The provider returns these artificial status codes, so controllers only ever need to check `statusCode`:
`510` no network interface · `503` online but no internet · `523` server unreachable · `524` timeout · `511` unknown failure.

Only GET, PUT and DELETE are retried (twice, with backoff). POST is never retried, so a flaky connection can't create duplicate records.

## Offline response cache (network-first)

Successful GET responses can be saved (encrypted, in Hive) and shown when the network fails, so a screen
shows the last data it received instead of an empty state. All settings live in `lib/app/config/app_response_cache_config.dart`:

| Setting | Default | Meaning |
|---|---|---|
| `enableResponseCache` | `false` | Master switch. When `false`, nothing is cached and any old cache is wiped on start |
| `maxCacheSizeBytes` | 20 MB | Least recently used entries are evicted beyond this |
| `maxAge` | 7 days | Older entries are never shown and are wiped automatically |

Opt in per request, in the repository: `cachePolicy: CachePolicy.networkFirst` (the default is `networkOnly`).
There is one entry per endpoint per user, and it is returned only when the request params match exactly.
Logout wipes the cache. To refresh a screen when the connection comes back, add `with OfflineAware` to its controller and implement `onReconnect()`.

## Developer Mode

On the login logo (wrapped in `DevGestureDetector`): **double-tap → swipe up → swipe right**.
After that, failed requests (>300) open a log dialog with the method, URL, headers, payload and response,
with Copy / Save / **Copy cURL**. A long press over 3s enables *core* mode, which logs every request.

## Testing

| File | Covers |
|---|---|
| `test/app_smoke_test.dart` | Boots the real app (InitBindings → Splash → Login/Dashboard), login form validation, no layout overflow |
| `test/cache_field_test.dart` | `CacheField` persistence semantics |
| `test/response_cache_test.dart` | Offline cache: params matching, expiry, LRU, encryption, logout wipe |
| `test/widget_test.dart` | Pure helpers (`Functions`, `DateTimeFunctions`, `ApiUtility`, formatters) |

Widget tests have no native plugins. The smoke test stubs the `connectivity_plus` channels and turns off
`google_fonts` runtime fetching. Follow the same approach when a new plugin runs during startup.

## Not included (add per project)

- **Firebase / push notifications.** These need per-project `google-services.json` / `GoogleService-Info.plist` (`flutterfire configure`).
  Add `firebase_core`, `firebase_messaging` and `flutter_local_notifications`, then initialize them in `main()` after `InitBindings`.
- Printing/Bluetooth, camera, maps, webviews, charts: add them when the app needs them.

## Before shipping to production

- `AppHttpOverrides` (in `api_provider.dart`, set in `InitBindings`) **accepts every SSL certificate**.
  Remove it, or restrict it to your own host, for production builds.
- Replace the `com.example.devfriend` application id / bundle id (Android `build.gradle.kts`, iOS project) with the real one,
  and set up release signing (the release build type currently signs with the debug keys).
- `google_fonts` downloads Roboto Flex at runtime. To work offline on first launch, bundle the font files under `assets/` (google_fonts uses bundled files automatically).
