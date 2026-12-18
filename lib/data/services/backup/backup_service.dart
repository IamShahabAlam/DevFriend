import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:get/get.dart';
import 'package:hive_ce/hive.dart';
import 'package:path_provider/path_provider.dart';

import '../../../app/utils/custom_functions/logger.dart';
import '../../../app/service/getx_service/hive_service.dart';
import '../../../app/utils/custom_functions/safe_zip.dart';
import '../../../app/config/app_info.dart';
import '../../../app/service/data_events.dart';
import '../../repositories/backup/backup_codec.dart';

/// Result of building an export.
class BackupExport {
  BackupExport(this.bytes, this.counts, this.files, this.skippedFileRecords);
  final Uint8List bytes;
  final Map<String, int> counts; // box → records
  final int files;

  /// Records left out because they reference files and files were not selected.
  final int skippedFileRecords;
}

/// Local backup/restore of DevFriend data as `.devfriend.zip` (APP-06, spec §4.3).
///
/// Restore is staged and journaled: before anything is written, the previous value of every key that
/// will change is stored in the encrypted `import_journal` box. If the app dies mid-restore, the next
/// launch rolls the changes back ([recoverInterruptedRestore]); a finished restore clears the journal.
class BackupService extends GetxService {
  BackupService({Future<Directory> Function()? documentsDir}) : _docsDir = documentsDir ?? getApplicationDocumentsDirectory;

  static BackupService get to => Get.find();

  final Future<Directory> Function() _docsDir;

  /// Set when an interrupted restore was rolled back at startup; shown once on Home.
  final recoveryNotice = RxnString();

  // ---------------------------------------------------------------- export

  Future<BackupExport> export(Set<String> scopeIds, {bool includeFiles = false, DateTime? now}) async {
    final boxes = <String, Map<String, Object?>>{};
    var skipped = 0;
    for (final scope in BackupScope.all.where((s) => scopeIds.contains(s.id))) {
      for (final name in scope.boxes) {
        final box = await HiveService.to.box(name);
        final records = <String, Object?>{};
        for (final k in box.keys) {
          final v = _jsonSafe(box.get(k));
          if (!includeFiles && BackupPlanner.fileRefsIn([v]).isNotEmpty) {
            skipped++;
            continue;
          }
          records['$k'] = v;
        }
        boxes[name] = records;
      }
    }
    final files = <String, Uint8List>{};
    if (includeFiles) {
      final docs = await _docsDir();
      for (final ref in BackupPlanner.fileRefsIn(boxes.values.expand((m) => m.values))) {
        if (!SafeZip.isSafePath(ref)) continue;
        final f = File('${docs.path}/$ref');
        if (await f.exists()) files[ref] = await f.readAsBytes();
      }
    }
    final createdAt = now ?? DateTime.now().toUtc();
    final scopes = scopeIds.toList();
    // Compression can take a while for large workspaces: keep it off the UI isolate.
    final bytes = await Isolate.run(() => BackupCodec.encode(
          boxes: boxes,
          files: files,
          scopes: scopes,
          createdAt: createdAt,
          appVersion: AppInfo.version,
          appBuild: AppInfo.build,
        ));
    return BackupExport(bytes, {for (final e in boxes.entries) e.key: e.value.length}, files.length, skipped);
  }

  /// Converts Hive values (which may be `Map<dynamic, dynamic>`) to JSON-encodable structures.
  static Object? _jsonSafe(Object? v) {
    if (v == null || v is String || v is bool || v is num) return v;
    if (v is List) return [for (final x in v) _jsonSafe(x)];
    if (v is Map) return {for (final e in v.entries) '${e.key}': _jsonSafe(e.value)};
    if (v is DateTime) return v.toUtc().toIso8601String();
    return '$v';
  }

  static String fileName(DateTime now) {
    String two(int n) => n.toString().padLeft(2, '0');
    final l = now.toLocal();
    return 'devfriend-backup-${l.year}${two(l.month)}${two(l.day)}-${two(l.hour)}${two(l.minute)}${BackupCodec.fileExtension}';
  }

  // ---------------------------------------------------------------- import

  /// Validates a backup file (throws [BackupException] with a user-facing message).
  BackupContents read(Uint8List bytes) => BackupCodec.decode(bytes);

  Future<Map<String, Set<String>>> existingKeys(Iterable<String> boxes) async => {
        for (final b in boxes) b: (await HiveService.to.box(b)).keys.map((k) => '$k').toSet(),
      };

  Future<Set<String>> existingFiles(Iterable<String> refs) async {
    final docs = await _docsDir();
    final out = <String>{};
    for (final r in refs) {
      if (SafeZip.isSafePath(r) && await File('${docs.path}/$r').exists()) out.add(r);
    }
    return out;
  }

  Future<StagedImport> stage(BackupContents c, Set<String> boxes, ConflictPolicy policy) async {
    final keys = await existingKeys(c.boxes.keys.where(boxes.contains));
    final files = await existingFiles(c.files.keys);
    return BackupPlanner.stage(c, boxes, policy, keys, existingFiles: files);
  }

  /// Applies a staged import with a rollback journal. On failure everything written is rolled back and
  /// the error rethrown as [BackupException].
  Future<ImportSummary> commit(StagedImport s) async {
    final journal = await HiveService.to.box(Boxes.importJournal);
    await journal.clear();
    final docs = await _docsDir();
    final newFiles = <String>[];
    try {
      // 1. Journal: previous values of every key we will write, and files we will create.
      var i = 0;
      for (final e in s.writes.entries) {
        final box = await HiveService.to.box(e.key);
        for (final k in e.value.keys) {
          final had = box.containsKey(k);
          await journal.put('e${i++}', {'b': e.key, 'k': k, 'had': had, 'old': had ? box.get(k) : null});
        }
      }
      for (final ref in s.files.keys) {
        if (!await File('${docs.path}/$ref').exists()) newFiles.add(ref);
      }
      await journal.put('files', newFiles);
      await journal.put('state', 'applying');

      // 2. Apply.
      for (final e in s.writes.entries) {
        await (await HiveService.to.box(e.key)).putAll(e.value);
      }
      for (final f in s.files.entries) {
        if (!SafeZip.isSafePath(f.key)) continue;
        final file = File('${docs.path}/${f.key}');
        await file.parent.create(recursive: true);
        await file.writeAsBytes(f.value, flush: true);
      }

      // 3. Done.
      await journal.clear();
      DataEvents.notify(s.writes.keys);
      return s.summary;
    } catch (e) {
      Logger.logs('Restore failed, rolling back: $e');
      await _rollback(journal, docs);
      DataEvents.notify(s.writes.keys);
      throw BackupException('The restore could not be completed and was rolled back. Your previous data is unchanged. ($e)');
    }
  }

  /// Called once at startup: rolls back a restore that was interrupted (app killed mid-write).
  Future<void> recoverInterruptedRestore() async {
    try {
      final journal = await HiveService.to.box(Boxes.importJournal);
      if (journal.get('state') != 'applying') {
        if (journal.isNotEmpty) await journal.clear(); // journal written but nothing applied yet
        return;
      }
      final touched = await _rollback(journal, await _docsDir());
      DataEvents.notify(touched);
      recoveryNotice.value = 'A backup restore was interrupted. DevFriend rolled it back, so your previous data is unchanged.';
    } catch (e) {
      Logger.logs('Restore recovery failed: $e');
    }
  }

  Future<Set<String>> _rollback(Box<dynamic> journal, Directory docs) async {
    final touched = <String>{};
    for (final k in journal.keys.toList()) {
      if (k is! String || !k.startsWith('e')) continue;
      final m = journal.get(k);
      if (m is! Map) continue;
      final boxName = '${m['b']}';
      if (!Boxes.all.contains(boxName)) continue;
      final box = await HiveService.to.box(boxName);
      touched.add(boxName);
      if (m['had'] == true) {
        await box.put(m['k'], m['old']);
      } else {
        await box.delete(m['k']);
      }
    }
    final files = journal.get('files');
    if (files is List) {
      for (final ref in files.whereType<String>()) {
        if (!SafeZip.isSafePath(ref)) continue;
        final f = File('${docs.path}/$ref');
        if (await f.exists()) await f.delete();
      }
    }
    await journal.clear();
    return touched;
  }

  // ---------------------------------------------------------------- files owned by records

  /// Deletes app-private files referenced by records in [boxName] (before deleting the box).
  Future<void> deleteReferencedFiles(String boxName) async {
    try {
      final box = await HiveService.to.box(boxName);
      final docs = await _docsDir();
      for (final ref in BackupPlanner.fileRefsIn(box.values)) {
        if (!SafeZip.isSafePath(ref)) continue;
        final f = File('${docs.path}/$ref');
        if (await f.exists()) await f.delete();
      }
    } catch (e) {
      Logger.logs('Could not delete files referenced by $boxName: $e');
    }
  }
}
