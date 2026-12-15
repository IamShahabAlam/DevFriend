import 'dart:async';

/// App-wide notification that persisted data changed underneath the modules: a backup restore,
/// "Delete module data" or "Reset all" in Settings > Storage. Modules that keep in-memory caches or
/// indexes of Hive data listen and reload for the box names they own.
///
/// ```dart
/// _sub = DataEvents.changes.listen((boxes) {
///   if (boxes.contains(Boxes.apiRequests)) _rebuildIndex();
/// });
/// ```
class DataEvents {
  DataEvents._();

  static final StreamController<Set<String>> _ctrl = StreamController<Set<String>>.broadcast();

  static Stream<Set<String>> get changes => _ctrl.stream;

  static void notify(Iterable<String> boxNames) {
    final set = boxNames.toSet();
    if (set.isNotEmpty) _ctrl.add(set);
  }
}

/// Convention for records that point at an app-private file (saved reports, screenshots, large route
/// files, saved response payloads): store the path **relative to** `getApplicationDocumentsDirectory()`
/// under the record key [fileRefKey], e.g. `{'fileRef': 'artifacts/report-<uuid>.json'}`. Backup includes
/// such files only when the user selects the scope, and remaps them on import.
const String fileRefKey = 'fileRef';
