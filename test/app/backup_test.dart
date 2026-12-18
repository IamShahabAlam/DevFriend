import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:devfriend/data/repositories/backup/backup_codec.dart';
import 'package:devfriend/data/services/backup/backup_service.dart';
import 'package:devfriend/app/service/service_handler/settings_store.dart';
import 'package:devfriend/app/service/service_handler/tool_usage_store.dart';
import 'package:devfriend/app/service/getx_service/hive_service.dart';
import 'package:devfriend/app/utils/custom_functions/safe_zip.dart';
import 'package:get/get.dart';

import '../helpers/test_app.dart';

Uint8List _zip(Map<String, List<int>> entries) {
  final a = Archive();
  entries.forEach((name, bytes) => a.addFile(ArchiveFile(name, bytes.length, bytes)));
  return Uint8List.fromList(ZipEncoder().encode(a));
}

Map<String, Object?> _rec(String id, String name, [Map<String, Object?> extra = const {}]) => {'id': id, 'schema': 1, 'name': name, ...extra};

const _c1 = '11111111-1111-4111-8111-111111111111';
const _r1 = '22222222-2222-4222-8222-222222222222';
const _r2 = '33333333-3333-4333-8333-333333333333';

BackupContents _contents(Map<String, Map<String, Object?>> boxes, {Map<String, Uint8List> files = const {}}) => BackupCodec.decode(
      BackupCodec.encode(boxes: boxes, files: files, scopes: const ['api'], createdAt: DateTime.utc(2026, 1, 2, 3, 4), appVersion: '1.0.0', appBuild: 1),
    );

void main() {
  group('SafeZip', () {
    test('path validation rejects traversal, absolute, drive, backslash and control characters', () {
      for (final bad in ['../x', 'a/../../x', '/etc/passwd', 'C:/x', r'a\b', 'a//b', './a', 'a/./b', 'a\u0000b', '']) {
        expect(SafeZip.isSafePath(bad), isFalse, reason: bad);
      }
      for (final ok in ['manifest.json', 'data/api_requests.json', 'files/artifacts/report.json', 'dir/']) {
        expect(SafeZip.isSafePath(ok), isTrue, reason: ok);
      }
    });

    test('zip-slip entry is rejected before anything is read', () {
      final z = _zip({'../evil.txt': utf8.encode('x')});
      expect(() => SafeZip.read(z), throwsA(isA<SafeZipException>()));
    });

    test('expansion cap is enforced during decompression (zip bomb guard)', () {
      final z = _zip({'big.bin': Uint8List(5 * 1000 * 1000)}); // compresses to a few KB
      expect(() => SafeZip.read(z, limits: const SafeZipLimits(maxEntryBytes: 1000 * 1000)), throwsA(isA<SafeZipException>()));
      expect(() => SafeZip.read(z, limits: const SafeZipLimits(maxTotalBytes: 1000 * 1000)), throwsA(isA<SafeZipException>()));
      expect(() => SafeZip.read(z, limits: const SafeZipLimits(maxRatio: 10)), throwsA(isA<SafeZipException>()));
      // The default 200:1 ratio guard rejects it; an explicitly permissive limit reads it fully.
      expect(() => SafeZip.read(z), throwsA(isA<SafeZipException>()));
      expect(SafeZip.read(z, limits: const SafeZipLimits(maxRatio: 100000)).single.bytes.length, 5 * 1000 * 1000);
    });

    test('non-zip input and oversized archives are rejected', () {
      expect(() => SafeZip.read(Uint8List.fromList(utf8.encode('not a zip'))), throwsA(isA<SafeZipException>()));
      expect(() => SafeZip.read(Uint8List(100), limits: const SafeZipLimits(maxArchiveBytes: 10)), throwsA(isA<SafeZipException>()));
    });
  });

  group('BackupCodec', () {
    test('round-trips boxes, files and manifest metadata', () {
      final c = _contents({
        Boxes.apiCollections: {_c1: _rec(_c1, 'Shop API')},
        Boxes.apiRequests: {_r1: _rec(_r1, 'List items', {'collectionId': _c1})},
      }, files: {'artifacts/a.json': Uint8List.fromList(utf8.encode('{}'))});
      expect(c.formatVersion, 1);
      expect(c.createdAt, DateTime.utc(2026, 1, 2, 3, 4));
      expect(c.count(Boxes.apiRequests), 1);
      expect((c.boxes[Boxes.apiRequests]![_r1] as Map)['collectionId'], _c1);
      expect(utf8.decode(c.files['artifacts/a.json']!), '{}');
    });

    Uint8List tamper(void Function(Map<String, List<int>> entries) edit) {
      final good = BackupCodec.encode(
        boxes: {Boxes.apiRequests: {_r1: _rec(_r1, 'A')}},
        scopes: const ['api'],
        createdAt: DateTime.utc(2026),
        appVersion: '1.0.0',
        appBuild: 1,
      );
      final entries = {for (final e in SafeZip.read(good)) e.name: e.bytes.toList()};
      edit(entries);
      return _zip(entries);
    }

    test('modified data fails checksum validation', () {
      final z = tamper((e) => e['data/${Boxes.apiRequests}.json'] = utf8.encode(jsonEncode({'box': Boxes.apiRequests, 'records': {}})));
      expect(() => BackupCodec.decode(z), throwsA(isA<BackupException>().having((x) => x.message, 'message', contains('Checksum'))));
    });

    test('newer format, unknown box, missing manifest and unexpected files are rejected', () {
      Map<String, dynamic> manifest(Map<String, List<int>> e) => jsonDecode(utf8.decode(e['manifest.json']!)) as Map<String, dynamic>;
      final newer = tamper((e) {
        final m = manifest(e)..['formatVersion'] = 99;
        e['manifest.json'] = utf8.encode(jsonEncode(m));
      });
      expect(() => BackupCodec.decode(newer), throwsA(isA<BackupException>().having((x) => x.message, 'm', contains('newer'))));

      final unknown = tamper((e) {
        final m = manifest(e);
        (m['boxes'] as Map)['evil_box'] = {'path': 'data/evil_box.json', 'count': 0, 'sha256': ''};
        e['manifest.json'] = utf8.encode(jsonEncode(m));
        e['data/evil_box.json'] = utf8.encode('{}');
      });
      expect(() => BackupCodec.decode(unknown), throwsA(isA<BackupException>()));

      expect(() => BackupCodec.decode(tamper((e) => e.remove('manifest.json'))), throwsA(isA<BackupException>()));
      expect(() => BackupCodec.decode(tamper((e) => e['script.sh'] = utf8.encode('rm -rf'))), throwsA(isA<BackupException>()));
      expect(() => BackupCodec.decode(tamper((e) => e['files/unlisted.bin'] = [1, 2])), throwsA(isA<BackupException>()));
    });
  });

  group('BackupPlanner', () {
    final backup = _contents({
      Boxes.apiCollections: {_c1: _rec(_c1, 'Shop API')},
      Boxes.apiRequests: {
        _r1: _rec(_r1, 'List items', {'collectionId': _c1}),
        _r2: _rec(_r2, 'Get item', {'collectionId': _c1}),
      },
      Boxes.appSettings: {'themeMode': 'dark', 'speedUnit': 'Kbps'},
    });
    final boxes = {Boxes.apiCollections, Boxes.apiRequests, Boxes.appSettings};
    final existing = {
      Boxes.apiCollections: {_c1},
      Boxes.apiRequests: {_r1},
      Boxes.appSettings: {'themeMode'},
    };

    test('preview counts new and conflicting items', () {
      final p = {for (final x in BackupPlanner.preview(backup, boxes, existing)) x.box: x};
      expect(p[Boxes.apiRequests]!.incoming, 2);
      expect(p[Boxes.apiRequests]!.conflicts, 1);
      expect(p[Boxes.apiCollections]!.added, 0);
    });

    test('keep both re-keys conflicting records and rewrites references consistently', () {
      var n = 0;
      final s = BackupPlanner.stage(backup, boxes, ConflictPolicy.keepBoth, existing, newId: () => 'aaaaaaaa-0000-4000-8000-00000000000${n++}');
      final cols = s.writes[Boxes.apiCollections]!;
      final reqs = s.writes[Boxes.apiRequests]!;
      expect(cols.containsKey(_c1), isFalse);
      final newC = cols.keys.single;
      expect((cols[newC] as Map)['id'], newC);
      expect((cols[newC] as Map)['name'], 'Shop API (imported)');
      // r1 conflicted → new id; r2 did not → same id; both point at the new collection id.
      expect(reqs.containsKey(_r1), isFalse);
      expect(reqs.containsKey(_r2), isTrue);
      for (final v in reqs.values) {
        expect((v as Map)['collectionId'], newC);
      }
      // Settings conflicts keep the current value; new settings are added.
      expect(s.writes[Boxes.appSettings], {'speedUnit': 'Kbps'});
      expect(s.summary.duplicated, 2);
      expect(s.summary.added, 2);
      expect(s.summary.skipped, 1);
    });

    test('replace overwrites, skip only adds', () {
      final r = BackupPlanner.stage(backup, boxes, ConflictPolicy.replace, existing);
      expect(r.writes[Boxes.apiRequests]!.keys, containsAll([_r1, _r2]));
      expect(r.writes[Boxes.appSettings]!['themeMode'], 'dark');
      expect(r.summary.replaced, 3);

      final k = BackupPlanner.stage(backup, boxes, ConflictPolicy.skip, existing);
      expect(k.writes[Boxes.apiRequests]!.keys, [_r2]);
      expect(k.writes[Boxes.apiCollections], isEmpty);
      expect(k.summary.skipped, 3);
    });

    test('unselected boxes are never written', () {
      final s = BackupPlanner.stage(backup, {Boxes.apiRequests}, ConflictPolicy.replace, existing);
      expect(s.writes.keys, [Boxes.apiRequests]);
    });

    test('conflicting files are kept and the imported copy is renamed and re-referenced', () {
      const a1 = '44444444-4444-4444-8444-444444444444';
      final c = _contents({
        Boxes.savedArtifacts: {a1: _rec(a1, 'Report', {'fileRef': 'artifacts/report.json'})},
      }, files: {'artifacts/report.json': Uint8List.fromList([1, 2, 3])});
      final s = BackupPlanner.stage(c, {Boxes.savedArtifacts}, ConflictPolicy.keepBoth, {Boxes.savedArtifacts: {}},
          existingFiles: {'artifacts/report.json'}, newId: () => 'bbbbbbbb-0000-4000-8000-000000000000');
      expect(s.files.keys.single, 'artifacts/report-bbbbbbbb.json');
      expect((s.writes[Boxes.savedArtifacts]![a1] as Map)['fileRef'], 'artifacts/report-bbbbbbbb.json');
    });
  });

  group('BackupService (file-backed Hive)', () {
    late TestEnv env;
    late Directory docs;

    setUp(() async {
      env = await TestEnv.bootServices();
      docs = Directory.systemTemp.createTempSync('devfriend_docs');
      Get.replace(BackupService(documentsDir: () async => docs));
    });

    tearDown(() async {
      await env.dispose();
      if (docs.existsSync()) docs.deleteSync(recursive: true);
    });

    test('export → delete → restore brings data back; secrets are not in the archive', () async {
      final cols = await HiveService.to.box(Boxes.apiCollections);
      final reqs = await HiveService.to.box(Boxes.apiRequests);
      await cols.put(_c1, _rec(_c1, 'Shop API'));
      await reqs.put(_r1, _rec(_r1, 'Login', {'collectionId': _c1, 'auth': {'type': 'bearer', 'secretRef': 'devfriend.secret.api.x'}}));
      await HiveService.to.secure.write('devfriend.secret.api.x', 'super-secret-token');
      await ToolUsageStore.to.toggleFavorite('kit.json');

      final export = await BackupService.to.export({'api', 'settings'});
      expect(export.counts[Boxes.apiRequests], 1);
      final text = SafeZip.read(export.bytes).map((e) => utf8.decode(e.bytes, allowMalformed: true)).join();
      expect(text.contains('super-secret-token'), isFalse);
      expect(text.contains('devfriend.hive.key'), isFalse);

      await cols.clear();
      await reqs.clear();
      await ToolUsageStore.to.toggleFavorite('kit.json'); // unpin

      final c = BackupService.to.read(export.bytes);
      final staged = await BackupService.to.stage(c, {...BackupScope.byId('api')!.boxes, ...BackupScope.byId('settings')!.boxes}, ConflictPolicy.replace);
      final summary = await BackupService.to.commit(staged);
      expect(summary.added + summary.replaced, greaterThan(0));
      expect(((await HiveService.to.box(Boxes.apiRequests)).get(_r1) as Map)['collectionId'], _c1);
      // Stores reload from the data-changed event.
      await Future<void>.delayed(Duration.zero);
      expect(ToolUsageStore.to.favorites.value, contains('kit.json'));
      expect((await HiveService.to.box(Boxes.importJournal)).isEmpty, isTrue);
    });

    test('records with files are skipped unless files are included; included files restore to app storage', () async {
      const a1 = '55555555-5555-4555-8555-555555555555';
      File('${docs.path}/artifacts/r.json')
        ..createSync(recursive: true)
        ..writeAsStringSync('{"report":true}');
      await (await HiveService.to.box(Boxes.savedArtifacts)).put(a1, _rec(a1, 'Report', {'fileRef': 'artifacts/r.json'}));

      final without = await BackupService.to.export({'artifacts'});
      expect(without.counts[Boxes.savedArtifacts], 0);
      expect(without.skippedFileRecords, 1);

      final withFiles = await BackupService.to.export({'artifacts'}, includeFiles: true);
      expect(withFiles.files, 1);
      File('${docs.path}/artifacts/r.json').deleteSync();
      await (await HiveService.to.box(Boxes.savedArtifacts)).clear();

      final staged = await BackupService.to.stage(BackupService.to.read(withFiles.bytes), {Boxes.savedArtifacts}, ConflictPolicy.keepBoth);
      await BackupService.to.commit(staged);
      expect(File('${docs.path}/artifacts/r.json').readAsStringSync(), '{"report":true}');
    });

    test('an interrupted restore is rolled back on the next start', () async {
      final reqs = await HiveService.to.box(Boxes.apiRequests);
      await reqs.put(_r1, _rec(_r1, 'Original'));
      // Simulate a crash after the journal was written and some writes were applied.
      final journal = await HiveService.to.box(Boxes.importJournal);
      await journal.put('e0', {'b': Boxes.apiRequests, 'k': _r1, 'had': true, 'old': _rec(_r1, 'Original')});
      await journal.put('e1', {'b': Boxes.apiRequests, 'k': _r2, 'had': false, 'old': null});
      await journal.put('files', <String>[]);
      await journal.put('state', 'applying');
      await reqs.put(_r1, _rec(_r1, 'Half-imported'));
      await reqs.put(_r2, _rec(_r2, 'New from backup'));

      final restarted = await env.restart(); // InitBindings runs recovery
      env = restarted;
      final after = await HiveService.to.box(Boxes.apiRequests);
      expect((after.get(_r1) as Map)['name'], 'Original');
      expect(after.containsKey(_r2), isFalse);
      expect(BackupService.to.recoveryNotice.value, isNotNull);
      expect((await HiveService.to.box(Boxes.importJournal)).isEmpty, isTrue);
    });

    test('every Hive box belongs to exactly one backup scope; sensitive scopes are opt-in', () {
      for (final b in Boxes.all) {
        expect(BackupScope.all.where((s) => s.boxes.contains(b)).length, 1, reason: b);
      }
      for (final s in BackupScope.all.where((s) => s.sensitive)) {
        expect(s.selectedByDefault, isFalse, reason: s.id);
      }
      expect(SettingsStore.to, isNotNull);
    });
  });
}
