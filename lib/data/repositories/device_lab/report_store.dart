import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';

import '../../../app/service/data_events.dart';
import '../../../app/utils/custom_functions/logger.dart';
import '../../../app/service/getx_service/hive_service.dart';
import '../../../app/utils/custom_functions/ids.dart';

/// Metadata of a saved device report (record in `Boxes.savedArtifacts`).
class SavedReport {
  const SavedReport({required this.id, required this.name, required this.fileRef, required this.size, required this.format, required this.createdAt});
  final String id;
  final String name;
  final String fileRef; // relative to getApplicationDocumentsDirectory()
  final int size;
  final String format; // text | json
  final DateTime createdAt;

  /// Validates a stored record; returns null (caller logs and skips) when it is not a device report or corrupt.
  static SavedReport? tryParse(Object? raw) {
    if (raw is! Map) return null;
    if (raw['type'] != ReportStore.type) return null;
    final id = raw['id'], name = raw['name'], ref = raw[fileRefKey], size = raw['size'], created = raw['createdAt'];
    if (id is! String || name is! String || ref is! String || size is! int || created is! String) return null;
    final at = DateTime.tryParse(created);
    if (at == null || ref.contains('..')) return null;
    return SavedReport(id: id, name: name, fileRef: ref, size: size, format: raw['format'] == 'json' ? 'json' : 'text', createdAt: at.toUtc());
  }
}

/// Explicit Save of a diagnostic report (spec §8.3): an app-private file under
/// `<documents>/artifacts/` plus a metadata record (schema 1, box key == id, `fileRef` relative path).
class ReportStore {
  ReportStore({Future<Directory> Function()? documentsDir}) : _docs = documentsDir ?? getApplicationDocumentsDirectory;

  static const type = 'device_report';
  static const schema = 1;

  final Future<Directory> Function() _docs;

  Future<SavedReport> save(String content, {required String format, required DateTime generatedAt}) async {
    final id = Ids.uuid();
    final ext = format == 'json' ? 'json' : 'txt';
    final ref = 'artifacts/device-report-$id.$ext';
    final docs = await _docs();
    final file = File('${docs.path}/$ref');
    await file.parent.create(recursive: true);
    final bytes = utf8.encode(content);
    await file.writeAsBytes(bytes, flush: true);
    final now = DateTime.now().toUtc().toIso8601String();
    final local = generatedAt.toLocal();
    String two(int v) => v.toString().padLeft(2, '0');
    final name = 'Device report ${local.year}-${two(local.month)}-${two(local.day)} ${two(local.hour)}:${two(local.minute)}';
    final record = <String, dynamic>{
      'id': id,
      'schema': schema,
      'type': type,
      'module': 'DEV',
      'name': name,
      fileRefKey: ref,
      'size': bytes.length,
      'format': format == 'json' ? 'json' : 'text',
      'mime': format == 'json' ? 'application/json' : 'text/plain',
      'createdAt': now,
      'updatedAt': now,
    };
    try {
      final box = await HiveService.to.box(Boxes.savedArtifacts);
      await box.put(id, record);
    } catch (e) {
      // Do not leave an orphan file when the record cannot be written.
      try {
        await file.delete();
      } catch (_) {}
      rethrow;
    }
    return SavedReport.tryParse(record)!;
  }

  Future<List<SavedReport>> list() async {
    final box = await HiveService.to.box(Boxes.savedArtifacts);
    final out = <SavedReport>[];
    for (final key in box.keys) {
      final raw = box.get(key);
      if (raw is Map && raw['type'] == type) {
        final r = SavedReport.tryParse(raw);
        if (r == null || r.id != key) {
          Logger.logs('Skipping corrupt saved report record "$key"', name: 'DeviceLab');
          continue;
        }
        out.add(r);
      }
    }
    out.sort((a, b) => b.createdAt.compareTo(a.createdAt));
    return out;
  }

  Future<File> fileOf(SavedReport r) async => File('${(await _docs()).path}/${r.fileRef}');

  Future<String?> read(SavedReport r) async {
    final f = await fileOf(r);
    return await f.exists() ? f.readAsString() : null;
  }

  /// Deletes the file and its record (user action).
  Future<void> delete(SavedReport r) async {
    try {
      final f = await fileOf(r);
      if (await f.exists()) await f.delete();
    } catch (e) {
      Logger.logs('Could not delete report file: $e', name: 'DeviceLab');
    }
    final box = await HiveService.to.box(Boxes.savedArtifacts);
    await box.delete(r.id);
  }
}
