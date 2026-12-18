import 'dart:io';

import 'package:devfriend/app/service/data_events.dart';
import 'package:devfriend/domain/platform/contracts/device_source.dart';
import 'package:devfriend/app/service/getx_service/hive_service.dart';
import 'package:devfriend/data/repositories/device_lab/device_lab_repository.dart';
import 'package:devfriend/data/services/device_lab/public_ip_service.dart';
import 'package:devfriend/data/repositories/device_lab/report_store.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../helpers/test_app.dart';

void main() {
  group('PublicIpService (local server, no internet)', () {
    late HttpServer server;
    var body = '203.0.113.7';
    var status = 200;

    setUp(() async {
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((req) {
        req.response
          ..statusCode = status
          ..write(body)
          ..close();
      });
    });
    tearDown(() => server.close(force: true));

    test('valid address becomes a sensitive external field', () async {
      body = '203.0.113.7\n';
      status = 200;
      final s = PublicIpService(endpoint: 'http://127.0.0.1:${server.port}/');
      expect(await s.lookup(), '203.0.113.7');
      expect(s.result.value!.source, FieldSource.external);
      expect(s.result.value!.sensitive, isTrue);
      expect(s.busy.value, isFalse);
      s.clear();
      expect(s.result.value, isNull);
    });

    test('garbage or HTTP errors give a human message and no value', () async {
      body = '<html>nope</html>';
      final s = PublicIpService(endpoint: 'http://127.0.0.1:${server.port}/');
      await expectLater(s.lookup(), throwsException);
      expect(s.result.value, isNull);
      expect(s.error.value, contains('unexpected'));
      status = 500;
      body = 'err';
      await expectLater(s.lookup(), throwsException);
      expect(s.error.value, contains('HTTP 500'));
    });
  });

  group('ReportStore', () {
    late TestEnv env;
    late Directory docs;

    setUp(() async {
      env = await TestEnv.bootServices();
      docs = Directory('${env.dir.path}/docs')..createSync();
    });
    tearDown(() => env.dispose());

    test('save writes an app-private file and a schema-1 record with a relative fileRef', () async {
      final store = ReportStore(documentsDir: () async => docs);
      final r = await store.save('{"a":1}', format: 'json', generatedAt: DateTime.utc(2026, 12, 15, 9, 30));
      expect(r.fileRef, startsWith('artifacts/device-report-'));
      expect(r.fileRef, endsWith('.json'));
      expect(File('${docs.path}/${r.fileRef}').readAsStringSync(), '{"a":1}');
      final rec = (await HiveService.to.box(Boxes.savedArtifacts)).get(r.id) as Map;
      expect(rec['id'], r.id);
      expect(rec['schema'], 1);
      expect(rec['type'], 'device_report');
      expect(rec[fileRefKey], r.fileRef);
      expect(rec['size'], 7);
      expect(DateTime.parse(rec['createdAt'] as String).isUtc, isTrue);
      expect(rec['updatedAt'], isNotNull);
      expect(await store.read(r), '{"a":1}');
    });

    test('list skips corrupt and foreign records; delete removes file and record', () async {
      final store = ReportStore(documentsDir: () async => docs);
      final a = await store.save('text', format: 'text', generatedAt: DateTime.utc(2026));
      final box = await HiveService.to.box(Boxes.savedArtifacts);
      await box.put('bad', {'type': 'device_report', 'id': 'bad'}); // corrupt
      await box.put('other', {'type': 'screenshot', 'id': 'other'}); // another module
      final list = await store.list();
      expect(list.map((r) => r.id), [a.id]);
      await store.delete(a);
      expect(File('${docs.path}/${a.fileRef}').existsSync(), isFalse);
      expect(box.get(a.id), isNull);
      expect(box.get('other'), isNotNull);
    });

    test('rejects path traversal in stored fileRef', () {
      expect(
        SavedReport.tryParse({'type': 'device_report', 'id': 'x', 'name': 'n', fileRefKey: '../etc', 'size': 1, 'createdAt': '2026-01-01T00:00:00Z'}),
        isNull,
      );
    });
  });
  group('DeviceLabRepository error mapping', () {
    test('platform errors become a human DeviceReadException; settings failures return false', () async {
      final src = _ThrowingSource();
      final repo = DeviceLabRepository(src);
      src.error = PlatformException(code: 'DEVICE_ERROR', message: 'StatFs failed');
      await expectLater(repo.snapshot(['storage']), throwsA(isA<DeviceReadException>().having((e) => e.message, 'message', contains('StatFs failed'))));
      src.error = MissingPluginException();
      await expectLater(repo.installedApps(), throwsA(isA<DeviceReadException>().having((e) => e.message, 'message', contains('not available in this build'))));
      src.error = StateError('unexpected');
      await expectLater(repo.sensors(), throwsA(isA<DeviceReadException>().having((e) => e.message, 'message', contains('Try Refresh'))));
      expect(await repo.openSettings(SettingsTarget.developer), isFalse);
    });
  });
}

class _ThrowingSource implements DeviceSource {
  Object error = StateError('x');

  @override
  Future<List<InstalledApp>> installedApps() async => throw error;
  @override
  Future<bool> openSettings(SettingsTarget target, {String? packageName}) async => throw error;
  @override
  Future<List<Map<String, dynamic>>> sensors() async => throw error;
  @override
  Future<List<DeviceSection>> snapshot(List<String> sectionIds) async => throw error;
}
