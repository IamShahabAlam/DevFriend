# DevFriend: implementation plan

Sources of truth: `DevFriend_Master_Product_and_Development_Spec.md` (behaviour) and `DevFriend_Interactive_Design.html` with its screenshots (visual design). Progress is tracked in `DEVELOPMENT_PROGRESS.md`, and each feature's status in `FEATURE_COMPLETION_MATRIX.md`.

## Phases

| Phase | Scope | Output |
|---|---|---|
| 0. Discovery and feasibility | Review the handoff; choose the stack; check feasibility of the VPN engine, mock location, overlay and capture, Postman compatibility, the script runtime and the background lifecycle | `TECHNICAL_DECISIONS.md` (ADR-01..13), open approval items |
| 1. Foundation | Design tokens and light/dark theme, bundled fonts, Hive (encrypted boxes, key in secure storage), `CacheField`, shell (Home/Tools/Favorites/Settings), tool registry, global search, favorites/recents/quick actions, sessions + Stop All, settings (theme, units, permissions, storage, about/licences), native contracts and channel clients, Android manifest/services, test harness with fake engines | Foundation tests |
| 2. Core modules (Dart) | Dev Toolkit (19 tools), API Lab (import/export, workspace, variables, HTTP engine, auth, response viewer, runner, history, comparison), Network Lab UI and speed test, Device Lab UI, Location Lab UI and logic, UI Inspector screenshot tools | Module unit and widget tests |
| 3. Native engines (Android) | Device bridge; mock-location foreground service with route playback; floating overlay with MediaProjection capture; VpnService engine (tier 1 blackhole, tier 2 hev-socks5-tunnel with packet-level shaping) | Debug APK, emulator checks |
| 4. iOS | Swift device bridge; honest Not supported states for network, location and overlay; screenshot workflows | Pending: needs a macOS build machine |
| 5. Shared data | `.devfriend.zip` backup/restore with journal and rollback; storage usage, clear and reset; retention limits | Backup tests |
| 6. Hardening and QA | Accessibility (320 px, 200% text, semantics), error and empty states, security review (secrets, TLS, imports), performance (2,000-request collections, large files off the UI isolate), routes test, full test suite, emulator pass | `TESTING_REPORT.md` |
| 7. Release preparation | Release APK/AAB build, licences/notices, docs, known limitations, store-policy notes | `CHANGELOG.md`, `KNOWN_LIMITATIONS.md` |

## How the work is organised

The foundation is built first and treated as frozen, so module work can run in parallel without conflicts:

- **Owned folders.** Each module lives in its own folder, with its own routes file and startup hook. A module edits only that folder.
- **Native contracts.** The contracts are abstract Dart classes. The native side and the Dart UI are built against the same contract, and tests use fakes.
- **Shared conventions.** Records, secrets, file references and data-changed events follow one convention (see `CLAUDE.md`), so backup/restore works generically across modules.
- **Vertical slices.** Device, Location and UI Inspector are each built Dart and Kotlin together. Network Lab is split into its UI and its VPN engine. API Lab is split into the client and the script interpreter.

## Definition of done (per feature)

1. Real behaviour matches the spec. Unsupported cases show an honest capability state, never a simulated result.
2. Loading, empty, success, error, offline and permission-denied states are handled where they apply.
3. Unit tests cover the logic, and widget tests cover the main screen flow. `flutter analyze` is clean.
4. Layouts work at 320 px wide and 200% text scale, in light and dark.
5. Android native features are checked on the emulator, with what was checked recorded in `TESTING_REPORT.md`. Real-device and iOS checks are listed as **pending**, never reported as passed.
