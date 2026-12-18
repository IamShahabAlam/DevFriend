# DevFriend: notes for Claude Code

DevFriend is a local-first developer toolkit for phones, built with Flutter and GetX. It has six modules: Network Lab, Location Lab, Device Lab, API Lab, UI Inspector and Dev Toolkit. There is no backend and no account. Architecture is in README.md; the reasons behind the decisions are in TECHNICAL_DECISIONS.md. The product spec is the source of truth for behaviour.

## Commands
- `flutter analyze`: must report "No issues found!" before work is done.
- `flutter test`: every test must pass. `test/app/foundation_test.dart` boots the whole app.

## Layout
- `lib/core/`: theme and tokens, storage (`HiveService`, `Boxes`, `CacheField`, `SecureStore`), native contracts and channel engines, `SessionManager`, shared widgets (`Df*`) and utils (`Format`, `Ids`, `SafeZip`).
- `lib/app/`: `InitBindings`, routes (`PageNames` + `appRoutes()`), `ToolRegistry`, stores, search, backup, `DataEvents`.
- `lib/features/<module>/`: screens (Controller + Binding + `GetView`), `logic/` (pure Dart, unit-tested), `data/` (repositories), `<module>_routes.dart` (GetPages and `register<Module>Services()`).
- Native code: `android/app/src/main/kotlin/com/devcatstudios/devfriend/<module>/`, plus the Swift device bridge in `ios/Runner/`.

## Platforms
- Only Android and iOS are targeted. Do not edit, update or add code under `web/`, `linux/`, `macos/` or `windows/`, and don't add platform-specific work for them. Leave changes that Flutter tooling generates there (plugin registrants, icons) alone, and don't include them in commits unless the user asks.

## Rules
- Views → controllers → repositories/services/engines. Views never touch Hive, dio or channels.
- New screen: add a `PageNames` constant, add a `GetPage` with its binding in the module's routes file, and add a `ToolRegistry` entry if users should be able to search for it.
- Records are JSON maps keyed by `id` (UUID from `Ids.uuid()`) and carry `schema`, `createdAt` and `updatedAt`.
- Secret values go only into `HiveService.to.secure` under `devfriend.secret.<module>.<uuid>`; the record stores the reference. A file reference is a path relative to the documents directory, under `fileRef`.
- Modules that cache Hive data listen to `DataEvents.changes`.
- Capabilities come from the native engine (`CapabilityStatus`). Never fake a result or show "Running" based on persisted state alone.
- No `HttpOverrides`, no TLS bypass, no telemetry, no hard-coded endpoints or credentials. Imported content is never run automatically.
- Catch errors at controller boundaries and log with `Logger.logs`, never `print`. Use `PopScope`, check `context.mounted` after `await`, and give public functions explicit types.
- Layouts must work at 320 px wide and 200% text scale, in light and dark. Use `context.df` and `context.cs` for colours, never hex values.
- Widget tests use `pumpApp()`, which runs Hive in memory. Wrap real file or network I/O in `tester.runAsync`. Native engines are faked with `FakeEngines`.
- Commit only when the user asks. Never commit signing keys.
