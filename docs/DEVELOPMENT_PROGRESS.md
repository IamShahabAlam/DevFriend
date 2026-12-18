# DevFriend: development progress

The phases are defined in `IMPLEMENTATION_PLAN.md`.

| Phase | Status | Notes |
|---|---|---|
| 0. Discovery and feasibility | Done | ADR-01..14 in `TECHNICAL_DECISIONS.md`. |
| 1. Foundation | Done | Theme, storage, shell, registry, search, sessions, settings, native contracts, test harness. |
| 2. Core modules (Dart) | Done | All six modules, with routes and tests. |
| 3. Native engines (Android) | Done, device verification pending | VPN engine (with hev-socks5-tunnel), mock location service, overlay and capture service, device bridge. They compile and package into the APK. Real-device checks are pending. |
| 4. iOS | Code written, not built | Needs macOS and Xcode. Network, location and overlay show honest Not supported states. |
| 5. Shared data | Done | `.devfriend.zip` backup and restore, storage usage, clear and reset, retention limits. |
| 6. Hardening and QA | Done for automated tests | Full suite passes; 320 px / 200% text checks run per module. See `TESTING_REPORT.md`. |
| 7. Release preparation | Partly done | Release APK builds with R8. App id `com.devcatstudios.devfriend` set on Android and iOS; release signing is read from `android/key.properties`; draft Play declarations are in `RELEASE_CHECKLIST.md`. Still to do: create the keystore, Apple team and App ID, and submit the store declarations. |

## Log

### 2026-12-14
- Ported the GetX starter baseline, then replaced it with the DevFriend foundation: tokens, theme, Hive with an encryption key in secure storage, `CacheField`, shell, registry, search, sessions, settings.
- Wrote the native contracts and channel engines, the Android manifest and services, and the test harness with fake engines.

### 2026-12-15
- Built the six modules in parallel: Dart UIs and logic, Kotlin engines, the Swift device bridge.
- Vendored hev-socks5-tunnel 2.21.0 (MIT) with a CMake build for arm64-v8a, armeabi-v7a and x86_64. Registered its licences on the in-app licences page.
- Added backup/restore (APP-06), `SafeZip`, `DataEvents` and the routes test.
- Pinned `permission_handler_android` to 13.0.1 so the project builds with Android Gradle Plugin 8.11.
- Finishing pass, after the module agents were cut off by a usage limit:
  - Removed a leftover benchmark probe test, which was the only analyzer issue.
  - Script interpreter: updated three tests that still treated `instanceOf`/`closeTo` as unsupported. Both chains are now implemented; the tests use chains that are still unsupported. The sandbox test now asserts the current `Function`-constructor guard.
  - API Lab widget tests:
    - `testWidgets` installs a mock `HttpOverrides` that answers every request with 400, so these tests now restore the real client for their loopback server.
    - Off-screen taps are scrolled into view first.
    - `DfStatTile` text is read through its rich-text span.
  - UI Inspector: rewrote a test that deadlocked by draining picked colours from two zones.
  - Release build: added R8 rules for the optional ML Kit script recognizers and kept the hev JNI class.
  - Registry: Network Lab is now findable for intermittent, domain-blocking and DNS-failure searches (NET-08..10).
  - Wrote `FEATURE_COMPLETION_MATRIX.md`, `TESTING_REPORT.md`, `KNOWN_LIMITATIONS.md` and `CHANGELOG.md`.
- Release APK (x86_64) smoke-tested on the emulator: it launches, all six modules open, native engines report real capability states, no crashes. Full suite: 704 passed. `flutter analyze`: no issues.

### 2026-12-16 to 2026-12-17
- API Lab: optional Postman account connection (ADR-14). API key (US/EU) or browser sign-in through Postman's remote MCP server with OAuth 2.1 + PKCE; workspace pull sync with conflict and remote-deletion marking; confirmed single-request publish; revoke and delete on disconnect. Auth browser bridges on Android (`AuthRedirectActivity`) and iOS (`ASWebAuthenticationSession`). New `api_postman` box and opt-in backup scope.

### 2026-12-18
- Vendored hev-socks5-tunnel into the repository. It had been a local nested git checkout with submodules, so it was never committed and a fresh clone could not build the network engine. Same pinned versions, unmodified source; only the nested `.git` metadata was removed.
- Release identity: `com.devcatstudios.devfriend` on Android (application id, namespace, Kotlin packages in `main` and `debug`, JNI `PKGNAME`, R8 rule, intent actions, OAuth redirect scheme) and iOS (Runner and RunnerTests bundle ids). Android release signing is read from `android/key.properties`, with the debug key as fallback. Added `RELEASE_CHECKLIST.md` with signing steps and draft Play declarations.
- Docs brought up to date with the Postman work (README, CHANGELOG, matrix, limitations, ADR-14).
- Full suite: 765 passed. `flutter analyze`: no issues. Release APK built and inspected (package name, JNI class path on all ABIs, R8 kept class). Not yet run on a device or emulator with the new id.
