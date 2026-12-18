import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';

import '../../../app/service/getx_service/hive_service.dart';
import '../../../app/utils/custom_functions/ids.dart';
import '../../../app/utils/custom_functions/safe_zip.dart';
import '../../../app/service/data_events.dart';

/// User-selectable backup scopes (spec §4.3, APP-06). Every Hive box belongs to exactly one scope.
class BackupScope {
  const BackupScope(this.id, this.label, this.description, this.boxes, {this.selectedByDefault = true, this.sensitive = false});
  final String id;
  final String label;
  final String description;
  final List<String> boxes;
  final bool selectedByDefault;

  /// Location trails, drafts, history or saved files: excluded unless the user opts in, with a warning.
  final bool sensitive;

  static const all = <BackupScope>[
    BackupScope('settings', 'Settings & favorites', 'Theme, units, favorites, quick actions and tool preferences',
        [Boxes.appSettings, Boxes.toolUsage, Boxes.toolPreferences, Boxes.uiPreferences]),
    BackupScope('network', 'Network profiles', 'Saved simulation presets (never auto-start)', [Boxes.networkProfiles]),
    BackupScope('networkHistory', 'Speed-test history', 'Measured results and timestamps', [Boxes.networkHistory], selectedByDefault: false),
    BackupScope('location', 'Places, routes & geofences', 'Saved coordinates and routes', [Boxes.locationPlaces, Boxes.locationRoutes, Boxes.locationGeofences],
        selectedByDefault: false, sensitive: true),
    BackupScope('api', 'API collections & environments', 'Collections, folders, requests, environments and globals. Secret values are never included.',
        [Boxes.apiCollections, Boxes.apiFolders, Boxes.apiRequests, Boxes.apiEnvironments, Boxes.apiGlobals]),
    BackupScope('apiPostman', 'Postman sync state', 'Postman account name and email, chosen workspaces, last sync and the synced copies used to detect conflicts. Credentials are never included; connect again after restoring.',
        [Boxes.apiPostman], selectedByDefault: false, sensitive: true),
    BackupScope('apiDrafts', 'Unsaved API drafts', 'Request edits that were not saved yet', [Boxes.apiDrafts], selectedByDefault: false, sensitive: true),
    BackupScope('apiHistory', 'API history & saved responses', 'Request history, saved responses and runner reports',
        [Boxes.apiHistory, Boxes.apiSavedResponses, Boxes.apiRunnerRuns],
        selectedByDefault: false, sensitive: true),
    BackupScope('colors', 'Colors & palettes', 'Color history, palettes and saved inspector items', [Boxes.uiColorHistory, Boxes.uiSavedAssets]),
    BackupScope('snippets', 'Snippets', 'Snippet library. Contents of snippets marked secret are never included.', [Boxes.snippets]),
    BackupScope('artifacts', 'Saved reports & files', 'Device reports and other saved files', [Boxes.savedArtifacts], selectedByDefault: false, sensitive: true),
  ];

  static BackupScope? byId(String id) {
    for (final s in all) {
      if (s.id == id) return s;
    }
    return null;
  }

  static BackupScope? ofBox(String box) {
    for (final s in all) {
      if (s.boxes.contains(box)) return s;
    }
    return null;
  }
}

/// Key/value preference boxes: entries are settings, not records, so "Keep both" does not apply.
const Set<String> settingsBoxes = {Boxes.appSettings, Boxes.toolUsage, Boxes.toolPreferences, Boxes.uiPreferences};

/// What a backup always leaves out; shown in the export preview and written to the manifest.
const List<String> alwaysExcluded = [
  'Secret values (API keys, tokens, passwords, secret variables and secret snippets) stay in this device\'s secure storage',
  'Cookies and sign-in state',
  'Encryption keys',
  'Running sessions (network simulation, mock location, overlays)',
];

class BackupException implements Exception {
  BackupException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// Parsed, validated backup contents.
class BackupContents {
  BackupContents({required this.formatVersion, required this.createdAt, required this.appVersion, required this.scopes, required this.boxes, required this.files});
  final int formatVersion;
  final DateTime createdAt;
  final String appVersion;
  final List<String> scopes;

  /// box name → (key → JSON-compatible value)
  final Map<String, Map<String, Object?>> boxes;

  /// relative file path (fileRef) → bytes
  final Map<String, Uint8List> files;

  int count(String box) => boxes[box]?.length ?? 0;
}

/// `.devfriend.zip` format v1:
/// ```text
/// manifest.json        {format, formatVersion, createdAt, app, scopes, boxes:{name:{path,count,sha256}},
///                       files:{fileRef:{path,size,sha256}}, excluded:[...]}
/// data/<box>.json      {"box": name, "records": {key: value}}
/// files/<fileRef>      referenced app-private files (only when selected)
/// ```
class BackupCodec {
  BackupCodec._();

  static const format = 'devfriend-backup';
  static const formatVersion = 1;
  static const fileExtension = '.devfriend.zip';

  static String _sha(List<int> b) => sha256.convert(b).toString();

  static Uint8List encode({
    required Map<String, Map<String, Object?>> boxes,
    Map<String, Uint8List> files = const {},
    required List<String> scopes,
    required DateTime createdAt,
    required String appVersion,
    required int appBuild,
  }) {
    final archive = Archive();
    final boxMeta = <String, Object?>{};
    for (final e in boxes.entries) {
      final bytes = utf8.encode(jsonEncode({'box': e.key, 'records': e.value}));
      final path = 'data/${e.key}.json';
      archive.addFile(ArchiveFile(path, bytes.length, bytes));
      boxMeta[e.key] = {'path': path, 'count': e.value.length, 'sha256': _sha(bytes)};
    }
    final fileMeta = <String, Object?>{};
    for (final e in files.entries) {
      if (!SafeZip.isSafePath(e.key)) throw BackupException('Unsafe file reference "${e.key}".');
      final path = 'files/${e.key}';
      archive.addFile(ArchiveFile(path, e.value.length, e.value));
      fileMeta[e.key] = {'path': path, 'size': e.value.length, 'sha256': _sha(e.value)};
    }
    final manifest = {
      'format': format,
      'formatVersion': formatVersion,
      'createdAt': createdAt.toUtc().toIso8601String(),
      'app': {'name': 'DevFriend', 'version': appVersion, 'build': appBuild},
      'scopes': scopes,
      'boxes': boxMeta,
      'files': fileMeta,
      'excluded': alwaysExcluded,
    };
    final mBytes = utf8.encode(const JsonEncoder.withIndent('  ').convert(manifest));
    archive.addFile(ArchiveFile('manifest.json', mBytes.length, mBytes));
    return Uint8List.fromList(ZipEncoder().encode(archive));
  }

  static bool _allowedName(String n) => n == 'manifest.json' || RegExp(r'^data/[a-z_]+\.json$').hasMatch(n) || n.startsWith('files/');

  /// Validates structure, paths, sizes, checksums, counts, box names and value types.
  static BackupContents decode(Uint8List zip, {SafeZipLimits limits = const SafeZipLimits()}) {
    final List<SafeZipEntry> entries;
    try {
      entries = SafeZip.read(zip, limits: limits, allow: _allowedName);
    } on SafeZipException catch (e) {
      throw BackupException(e.message);
    }
    final byName = {for (final e in entries) e.name: e.bytes};
    final mBytes = byName['manifest.json'];
    if (mBytes == null) throw BackupException('This file is not a DevFriend backup (manifest.json is missing).');
    final Map<String, dynamic> m;
    try {
      m = jsonDecode(utf8.decode(mBytes)) as Map<String, dynamic>;
    } catch (_) {
      throw BackupException('The backup manifest is not valid JSON.');
    }
    if (m['format'] != format) throw BackupException('This file is not a DevFriend backup.');
    final v = m['formatVersion'];
    if (v is! int || v < 1) throw BackupException('Unknown backup format version.');
    if (v > formatVersion) throw BackupException('This backup was made by a newer DevFriend (format $v). Update the app to restore it.');
    final created = DateTime.tryParse('${m['createdAt']}');
    if (created == null) throw BackupException('The backup creation time is invalid.');

    final boxes = <String, Map<String, Object?>>{};
    final boxMeta = m['boxes'];
    if (boxMeta is! Map) throw BackupException('The backup manifest has no data index.');
    for (final e in boxMeta.entries) {
      final name = '${e.key}';
      if (!Boxes.all.contains(name)) throw BackupException('Unknown data set "$name" in backup.');
      final meta = e.value;
      if (meta is! Map) throw BackupException('Invalid index entry for "$name".');
      final path = meta['path'];
      if (path != 'data/$name.json') throw BackupException('Invalid data path for "$name".');
      final bytes = byName[path];
      if (bytes == null) throw BackupException('"$path" is listed in the manifest but missing.');
      if (_sha(bytes) != meta['sha256']) throw BackupException('Checksum mismatch for "$name": the backup is damaged or was modified.');
      final Object? doc;
      try {
        doc = jsonDecode(utf8.decode(bytes));
      } catch (_) {
        throw BackupException('"$path" is not valid JSON.');
      }
      if (doc is! Map || doc['box'] != name || doc['records'] is! Map) throw BackupException('"$path" has an unexpected structure.');
      final records = <String, Object?>{};
      (doc['records'] as Map).forEach((k, val) => records['$k'] = val);
      if (records.length != meta['count']) throw BackupException('Record count mismatch for "$name".');
      boxes[name] = records;
    }

    final files = <String, Uint8List>{};
    final fileMeta = m['files'];
    if (fileMeta is Map) {
      for (final e in fileMeta.entries) {
        final ref = '${e.key}';
        final meta = e.value;
        if (!SafeZip.isSafePath(ref) || meta is! Map || meta['path'] != 'files/$ref') throw BackupException('Invalid file entry "$ref".');
        final bytes = byName['files/$ref'];
        if (bytes == null) throw BackupException('File "$ref" is listed in the manifest but missing.');
        if (_sha(bytes) != meta['sha256'] || bytes.length != meta['size']) throw BackupException('Checksum mismatch for file "$ref".');
        files[ref] = bytes;
      }
    }
    for (final n in byName.keys) {
      if (n.startsWith('files/') && !files.containsKey(n.substring(6))) throw BackupException('Unlisted file "$n" in backup.');
      if (n.startsWith('data/') && !boxes.containsKey(n.substring(5, n.length - 5))) throw BackupException('Unlisted data file "$n" in backup.');
    }
    final scopes = [for (final s in (m['scopes'] as List? ?? const [])) '$s'];
    return BackupContents(formatVersion: v, createdAt: created.toUtc(), appVersion: '${(m['app'] as Map?)?['version'] ?? '?'}', scopes: scopes, boxes: boxes, files: files);
  }
}

enum ConflictPolicy { keepBoth, replace, skip }

/// Per-box preview numbers.
class BoxPreview {
  const BoxPreview(this.box, this.incoming, this.conflicts);
  final String box;
  final int incoming;
  final int conflicts;
  int get added => incoming - conflicts;
}

/// The fully computed changes for one restore; applied by [BackupService.commit].
class StagedImport {
  StagedImport(this.writes, this.files, this.summary);

  /// box → key → value to put.
  final Map<String, Map<String, Object?>> writes;

  /// fileRef → bytes to write.
  final Map<String, Uint8List> files;
  final ImportSummary summary;
}

class ImportSummary {
  int added = 0;
  int replaced = 0;
  int skipped = 0;
  int duplicated = 0; // kept both: imported under a new id
  int files = 0;

  @override
  String toString() => '$added added, $replaced replaced, $duplicated kept as copies, $skipped skipped';
}

/// Pure planning logic: conflict detection, policy application and id remapping.
class BackupPlanner {
  BackupPlanner._();

  /// A value is a "record" when it is a map whose `id` equals its key (the module convention).
  static bool isRecord(String key, Object? value) => value is Map && value['id'] == key;

  static List<BoxPreview> preview(BackupContents c, Set<String> selectedBoxes, Map<String, Set<String>> existingKeys) => [
        for (final b in c.boxes.keys)
          if (selectedBoxes.contains(b)) BoxPreview(b, c.count(b), c.boxes[b]!.keys.where((k) => existingKeys[b]?.contains(k) ?? false).length),
      ];

  /// Builds the writes for [selectedBoxes] under [policy]. [existingKeys] are the keys currently stored,
  /// [existingFiles] the fileRefs that already exist on disk.
  static StagedImport stage(
    BackupContents c,
    Set<String> selectedBoxes,
    ConflictPolicy policy,
    Map<String, Set<String>> existingKeys, {
    Set<String> existingFiles = const {},
    String Function() newId = Ids.uuid,
  }) {
    final summary = ImportSummary();
    final remap = <String, String>{};
    final writes = <String, Map<String, Object?>>{};

    // Pass 1: decide per key, collecting id remaps for "keep both" record conflicts.
    final pending = <String, Map<String, Object?>>{};
    for (final b in c.boxes.keys) {
      if (!selectedBoxes.contains(b)) continue;
      final out = <String, Object?>{};
      c.boxes[b]!.forEach((key, value) {
        final exists = existingKeys[b]?.contains(key) ?? false;
        if (!exists) {
          out[key] = value;
          summary.added++;
          return;
        }
        switch (policy) {
          case ConflictPolicy.replace:
            out[key] = value;
            summary.replaced++;
          case ConflictPolicy.skip:
            summary.skipped++;
          case ConflictPolicy.keepBoth:
            if (!settingsBoxes.contains(b) && isRecord(key, value)) {
              final id = remap.putIfAbsent(key, newId);
              out[key] = value; // re-keyed in pass 2
              summary.duplicated++;
              assert(id.isNotEmpty);
            } else {
              summary.skipped++; // settings: keep the current value
            }
        }
      });
      pending[b] = out;
    }

    // Pass 2: apply remaps everywhere (keys, ids, cross-references) and mark copies.
    pending.forEach((b, records) {
      final out = <String, Object?>{};
      records.forEach((key, value) {
        final newKey = remap[key] ?? key;
        var v = remap.isEmpty ? value : _deepRemap(value, remap);
        if (remap.containsKey(key) && v is Map) v = _markCopy(v);
        out[newKey] = v;
      });
      writes[b] = out;
    });

    // Files referenced by written records; a different file already at the same path is kept and the
    // imported one stored under a new name.
    final files = <String, Uint8List>{};
    final fileRemap = <String, String>{};
    c.files.forEach((ref, bytes) {
      var target = ref;
      if (existingFiles.contains(ref)) {
        if (policy == ConflictPolicy.skip) return;
        if (policy == ConflictPolicy.keepBoth) {
          final dot = ref.lastIndexOf('.');
          final slash = ref.lastIndexOf('/');
          final id = newId().substring(0, 8);
          target = dot > slash ? '${ref.substring(0, dot)}-$id${ref.substring(dot)}' : '$ref-$id';
          fileRemap[ref] = target;
        }
      }
      files[target] = bytes;
    });
    if (fileRemap.isNotEmpty) {
      writes.updateAll((b, records) => records.map((k, v) => MapEntry(k, _remapFileRefs(v, fileRemap))));
    }
    // Only keep files that a written record actually references.
    final referenced = <String>{};
    for (final records in writes.values) {
      for (final v in records.values) {
        _collectFileRefs(v, referenced);
      }
    }
    files.removeWhere((ref, _) => !referenced.contains(ref));
    summary.files = files.length;
    return StagedImport(writes, files, summary);
  }

  static Object? _deepRemap(Object? v, Map<String, String> remap) {
    if (v is String) return remap[v] ?? v;
    if (v is List) return [for (final x in v) _deepRemap(x, remap)];
    if (v is Map) return {for (final e in v.entries) (remap['${e.key}'] ?? '${e.key}'): _deepRemap(e.value, remap)};
    return v;
  }

  static Map<String, Object?> _markCopy(Map v) {
    final m = Map<String, Object?>.from(v);
    for (final k in const ['name', 'title', 'label']) {
      final s = m[k];
      if (s is String && s.isNotEmpty) {
        m[k] = '$s (imported)';
        break;
      }
    }
    return m;
  }

  static Object? _remapFileRefs(Object? v, Map<String, String> fileRemap) {
    if (v is List) return [for (final x in v) _remapFileRefs(x, fileRemap)];
    if (v is Map) {
      return {
        for (final e in v.entries)
          '${e.key}': e.key == fileRefKey && e.value is String ? (fileRemap[e.value] ?? e.value) : _remapFileRefs(e.value, fileRemap),
      };
    }
    return v;
  }

  static void _collectFileRefs(Object? v, Set<String> out) {
    if (v is List) {
      for (final x in v) {
        _collectFileRefs(x, out);
      }
    } else if (v is Map) {
      v.forEach((k, val) {
        if (k == fileRefKey && val is String) out.add(val);
        _collectFileRefs(val, out);
      });
    }
  }

  /// fileRefs inside a set of values (used by export and storage cleanup).
  static Set<String> fileRefsIn(Iterable<Object?> values) {
    final out = <String>{};
    for (final v in values) {
      _collectFileRefs(v, out);
    }
    return out;
  }
}
