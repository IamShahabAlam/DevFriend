# DevFriend: notes for Claude Code

Flutter + GetX app. README.md is the source of truth for architecture and the feature pattern. Read it before adding a feature.

## Commands
- `flutter analyze`: must report "No issues found!" before work is done.
- `flutter test`: all tests must pass. `test/app_smoke_test.dart` boots the whole app.

## Rules
- Layers: View (`GetView<C>`) → Controller (`GetxController` + `Binding` at the bottom of the same file) → Repository (`lib/data/repositories/<module>/`) → `APIProvider.instance.request(...)`. Views never call repositories.
- Every new screen needs a `PageNames` constant (`lib/routes/app_pages.dart`) and a `GetPage` with its binding (`lib/routes/app_routes.dart`).
- Endpoints go in `ApiEndPoint` (one private class per module). Prefs keys go in `AppCache`. UI strings go in `AppStrings`. Asset names go in `AppAssets`.
- Persisted state uses `CacheField<T>` inside a store in `lib/app/service/service_handler/`. A new store must be registered in `InitBindings` and cleared in `AuthRepo.clearSession()`.
- Controller catch blocks call `ApiUtility.controllersCatch(e, methodName: '...')`. Log with `Logger.logs`, never `print`.
- Use `PopScope`, not `WillPopScope`. Check `context.mounted` after an `await`. Give public functions explicit parameter and return types.
- Reuse the widgets in `lib/app/utils/custom_widgets/` and the size helpers in `app_size_config.dart` before writing new ones.
- If a native plugin runs at startup, stub its channel in `test/app_smoke_test.dart`.
