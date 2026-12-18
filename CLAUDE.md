# DevFriend: notes for Claude Code

DevFriend is a local-first developer toolkit for phones, built with Flutter and GetX. It has six modules: Network Lab, Location Lab, Device Lab, API Lab, UI Inspector and Dev Toolkit. There is no backend and no account. Architecture is in README.md; the reasons behind the decisions are in docs/TECHNICAL_DECISIONS.md. The product spec is the source of truth for behaviour.

The structure is the team's GetX starter (`starter_proj_getx`) with a domain layer added: layer-first folders, modules grouped inside each layer. Keep it. Do not move the project to another layout (feature-first, a different state library) without the user's approval. ADR-15 explains why: it was replaced once without approval and had to be restored.

## Commands
- `flutter analyze`: must report "No issues found!" before work is done.
- `flutter test`: every test must pass. `test/app/foundation_test.dart` boots the whole app.

## Layout
Modules: `api_lab`, `dev_toolkit`, `device_lab`, `location_lab`, `network_lab`, `ui_inspector`.
- `lib/app/config/`: theme and tokens (`AppTheme`, `DfTokens`), `ToolRegistry`, app info.
- `lib/app/service/getx_service/`: `HiveService` (+ `Boxes`), `SecureStore`, `SessionManager`. `service_handler/`: `CacheField` and the stores (`SettingsStore`, `ToolUsageStore`). `data_events.dart`: `DataEvents`.
- `lib/app/utils/custom_functions/`: `Logger`, `Format`, `Ids`, `SafeZip`. `custom_widgets/`: shared `Df*` widgets, including `DfLocal`.
- `lib/domain/<module>/`: pure Dart logic and models, unit-tested. `lib/domain/platform/`: `CapabilityStatus` and the native contracts. Domain imports only `dart:`, pure packages, other domain files and `app/utils/custom_functions/`: never Flutter, GetX, Hive, Dio, data or presentation.
- `lib/data/repositories/<module>/`: records over Hive (plus `backup/`). `lib/data/providers/`: `platform/` channel engines, `api_lab/` HTTP, OAuth, MCP and Postman clients. `lib/data/services/<module>/`: long-lived `GetxService`s (sessions, orchestration). Data never imports presentation or routes.
- `lib/presentation/<module>/` and `lib/presentation/general/` (init_bindings, app_frame, shell, home, tools, favorites, sessions, settings, splash): Controller + Binding + `GetView` screens, widgets, global-search providers.
- `lib/routes/`: `PageNames`, `appRoutes()`, `navigation.dart` (`AppNav`, `SearchService`), `<module>_routes.dart` (GetPages and `register<Module>Services()`).
- Tests stay grouped by module under `test/features/<module>/`, `test/app/` and `test/core/`.
- Native code: `android/app/src/main/kotlin/com/devcatstudios/devfriend/<module>/`, plus the Swift device bridge in `ios/Runner/`.

## Platforms
- Only Android and iOS are targeted. Do not edit, update or add code under `web/`, `linux/`, `macos/` or `windows/`, and don't add platform-specific work for them. Leave changes that Flutter tooling generates there (plugin registrants, icons) alone, and don't include them in commits unless the user asks.

## Rules
- Layers: presentation → data → domain. Views → controllers → repositories/services/providers. Views never touch Hive, dio or channels.
- GetX only for state. Never write a `StatefulWidget`, `State<...>`, `setState` or `StatefulBuilder`.
  - Screens: `GetView<XController>` + `XBinding` on the GetPage.
  - Widget-local state (text/focus/scroll/animation controllers, toggles, dialogs): a `GetxController` hosted by `DfLocal<C>(create:, builder:, didUpdate:)`. Create disposables in `onInit` and dispose them in `onClose`. Put the old `didUpdateWidget` logic in a `sync(...)` passed as `didUpdate`. Use `GetSingleTickerProviderStateMixin` for animations and `WidgetsBindingObserver` on the controller for lifecycle. After an await, check `isClosed`.
  - Dialog or sheet state can be Rx values declared in the function that opens it, read inside `Obx`. Never `ObxValue` with an inline `.obs`: it resets when the parent rebuilds.
- New screen: add a `PageNames` constant, add a `GetPage` with its binding in `lib/routes/<module>_routes.dart`, and add a `ToolRegistry` entry if users should be able to search for it.
- Records are JSON maps keyed by `id` (UUID from `Ids.uuid()`) and carry `schema`, `createdAt` and `updatedAt`.
- Secret values go only into `HiveService.to.secure` under `devfriend.secret.<module>.<uuid>`; the record stores the reference. A file reference is a path relative to the documents directory, under `fileRef`.
- Modules that cache Hive data listen to `DataEvents.changes`.
- Capabilities come from the native engine (`CapabilityStatus`). Never fake a result or show "Running" based on persisted state alone.
- No `HttpOverrides`, no TLS bypass, no telemetry, no hard-coded endpoints or credentials. Imported content is never run automatically.
- Catch errors at controller boundaries and log with `Logger.logs`, never `print`. Use `PopScope`, check `context.mounted` after `await`, and give public functions explicit types.
- Layouts must work at 320 px wide and 200% text scale, in light and dark. Use `context.df` and `context.cs` for colours, never hex values.
- Widget tests use `pumpApp()`, which runs Hive in memory. Wrap real file or network I/O in `tester.runAsync`. Native engines are faked with `FakeEngines`.
- Commit only when the user asks. Never commit signing keys.
