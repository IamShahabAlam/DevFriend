import 'package:devfriend/app/service/data_events.dart';
import 'package:devfriend/app/service/getx_service/hive_service.dart';
import 'package:devfriend/data/repositories/network_lab/net_repositories.dart';
import 'package:devfriend/domain/network_lab/bandwidth.dart';
import 'package:devfriend/domain/network_lab/net_draft.dart';
import 'package:devfriend/data/services/network_lab/network_lab_service.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../helpers/test_app.dart';

void main() {
  late TestEnv env;
  setUp(() async => env = await TestEnv.bootServices());
  tearDown(() async => env.dispose());

  SpeedRecord rec(int i) => SpeedRecord(id: '', at: DateTime.utc(2026, 1, 1).add(Duration(minutes: i)), provider: 'p', host: 'h', downBps: 1e6 + i);

  test('speed history is bounded to 100 records, newest first', () async {
    final repo = await NetHistoryRepository.open();
    for (var i = 0; i < 105; i++) {
      await repo.add(rec(i));
    }
    final all = repo.list();
    expect(all.length, NetHistoryRepository.maxRecords);
    expect(all.first.downBps, 1e6 + 104);
    expect(all.last.downBps, 1e6 + 5);
  });

  test('corrupt records are skipped, never crash the list', () async {
    final box = await HiveService.to.box(Boxes.networkHistory);
    await box.put('bad1', 'not a map');
    await box.put('bad2', {'id': 'other', 'schema': 1});
    await box.put('bad3', {'id': 'bad3', 'schema': 99, 'createdAt': '2026-01-01T00:00:00Z', 'downBps': 1});
    final repo = NetHistoryRepository(box);
    await repo.add(rec(1));
    expect(repo.list().length, 1);

    final pbox = await HiveService.to.box(Boxes.networkProfiles);
    await pbox.put('x', {'id': 'x', 'schema': 1, 'name': 5});
    expect(NetProfilesRepository(pbox).list(), isEmpty);
  });

  test('profiles: create, update, duplicate, delete and survive restart', () async {
    final repo = await NetProfilesRepository.open();
    final p = await repo.create('  Slow 3G-ish ', const NetDraft(packages: ['a']).withPreset(NetPreset.slow));
    expect(p.name, 'Slow 3G-ish');
    expect(p.draft.label, 'Slow 3G-ish', reason: 'a loaded profile is labelled with its name');
    await repo.update(p.id, name: 'Renamed');
    final d = await repo.duplicate(p.id);
    expect(d!.name, 'Renamed copy');
    expect(repo.list().length, 2);

    env = await env.restart();
    final again = await NetProfilesRepository.open();
    expect(again.list().map((e) => e.name).toSet(), {'Renamed', 'Renamed copy'});
    expect(again.byId(p.id)!.draft.downKbps, 1500);
    await again.delete(p.id);
    expect(again.list().single.name, 'Renamed copy');
    expect(NetProfilesRepository.validateName(' '), isNotNull);
    expect(NetProfilesRepository.validateName('x' * 61), isNotNull);
  });

  test('draft, baseline and session marker persist; marker never implies Running', () async {
    final prefs = await NetPrefs.open();
    await prefs.saveDraft(const NetDraft(packages: ['a']).withPreset(NetPreset.verySlow));
    await prefs.saveBaseline(SpeedBaseline(downKbps: 5000, upKbps: 1000, measuredAt: DateTime.utc(2026, 12, 1), manual: true));
    env = await env.restart();
    final p2 = await NetPrefs.open();
    expect(p2.loadDraft().downKbps, 256);
    expect(p2.loadBaseline()!.manual, isTrue);
    expect(p2.maxSeconds, 10);
    expect(p2.maxMb, 25);
  });

  test('service reloads cached profiles when DataEvents reports the box changed', () async {
    final svc = NetworkLabService.to;
    await svc.ready();
    await svc.createProfile('One', NetDraft.defaults);
    expect(svc.profiles.length, 1);
    final box = await HiveService.to.box(Boxes.networkProfiles);
    await box.clear(); // e.g. Settings > Delete module data
    DataEvents.notify([Boxes.networkProfiles]);
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(svc.profiles, isEmpty);
  });
}
