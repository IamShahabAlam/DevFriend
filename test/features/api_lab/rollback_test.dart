import 'package:devfriend/app/service/getx_service/hive_service.dart';
import 'package:devfriend/data/repositories/api_lab/api_workspace.dart';
import 'package:devfriend/domain/api_lab/model.dart';
import 'package:devfriend/domain/api_lab/postman_cloud.dart';
import 'package:flutter_test/flutter_test.dart';

import 'postman_service_test.dart' show Harness;

/// Rollback of local changes to Postman-linked records: restores the last synced version of one record and
/// never writes to Postman.
void main() {
  late Harness h;
  setUp(() async {
    h = Harness(ConnectionMethod.apiKey);
    await h.boot();
  });
  tearDown(() => h.dispose());

  Future<ApiRequest> edit(String rid, void Function(ApiRequest r) change) async {
    final r = await h.hydrated(rid);
    change(r);
    await h.ws.saveRequest(r);
    return h.local(rid);
  }

  test('restores the synced content, keeps phone-only data and leaves other changes alone', () async {
    await h.connectAndSync();
    final before = requestFingerprint(await h.hydrated('r1'));
    await edit('r3', (r) => r.name = 'Other change');
    final edited = await edit('r1', (r) {
      r
        ..name = 'Changed'
        ..method = 'DELETE'
        ..assertions = [AssertionDef(type: AssertionType.statusEquals, expected: '204')]
        ..setRawUrl('https://elsewhere.example.test/x');
    });
    await h.ws.toggleFavorite(edited.id);
    await h.ws.saveDraft(edited.id, edited.copy()..name = 'draft');
    expect(edited.cloud!.hasLocalChanges, isTrue);

    final p = (await h.ws.rollbackPreview(LinkedKind.request, edited.id))!;
    expect(p.restorable, isTrue);
    expect(p.hasDraft, isTrue);
    expect(p.changes.map((c) => c.field), containsAll(['Name', 'Method', 'URL']));

    // Survives a restart between the change and the rollback.
    await h.restart();
    await h.ws.ensureLoaded();
    expect(await h.ws.rollback(LinkedKind.request, edited.id), RollbackResult.restored);
    final r = h.local('r1');
    expect(requestFingerprint(await h.hydrated('r1')), before);
    expect(r.id, edited.id);
    expect(r.cloud!.hasLocalChanges, isFalse);
    expect(r.cloud!.state, CloudState.synced);
    expect(r.favorite, isTrue);
    expect(r.assertions.single.expected, '204');
    expect(h.ws.hasDraft(r.id), isFalse);
    expect(h.local('r3').name, 'Other change');
    expect(h.server.writeAttempts, 0);
  });

  test('a secret auth value typed over a synced one comes back', () async {
    h.server.editRequest('r3', {
      'auth': {
        'type': 'bearer',
        'bearer': [
          {'key': 'token', 'value': 'synced-token-1', 'type': 'string'},
        ],
      },
    });
    await h.connectAndSync();
    expect((await h.hydrated('r3')).auth!.v('token'), 'synced-token-1');
    final r = await edit('r3', (r) => r.auth!.values['token'] = 'typed-on-phone');
    // A second save must not replace the remembered synced value.
    await edit('r3', (r) => r.auth!.values['token'] = 'typed-again');
    expect(await h.ws.rollback(LinkedKind.request, r.id), RollbackResult.restored);
    expect((await h.hydrated('r3')).auth!.v('token'), 'synced-token-1');
    expect(h.env.secure.data.values.where((v) => v.contains('typed')), isEmpty);
  });

  test('conflict: rollback returns to the last synced version and the next sync brings the newer one', () async {
    await h.connectAndSync();
    final synced = h.local('r3').name;
    final r = await edit('r3', (r) => r.name = 'Phone edit');
    h.server.editRequest('r3', {'name': 'Desktop edit'});
    await h.svc.sync();
    expect(h.local('r3').cloud!.state, CloudState.conflict);
    expect(h.local('r3').name, 'Phone edit');

    await h.ws.rollback(LinkedKind.request, r.id);
    expect(h.local('r3').name, synced);
    expect(h.local('r3').cloud!.state, CloudState.synced);
    expect(h.ws.pendingRemoteOf(r.id), isNull);
    final s = await h.svc.sync();
    expect(s.conflicts, 0);
    expect(h.local('r3').name, 'Desktop edit');
    expect(h.server.writeAttempts, 0);
  });

  test('conflict: Use Postman version also brings its secret auth value', () async {
    await h.connectAndSync();
    final r = await edit('r3', (r) => r.name = 'Phone edit');
    h.server.editRequest('r3', {
      'auth': {
        'type': 'bearer',
        'bearer': [
          {'key': 'token', 'value': 'remote-token', 'type': 'string'},
        ],
      },
    });
    await h.svc.sync();
    expect(await h.ws.usePendingRemote(r.id), isTrue);
    expect((await h.hydrated('r3')).auth!.v('token'), 'remote-token');
  });

  test('a request deleted in Postman gets its last synced content back and stays marked', () async {
    await h.connectAndSync();
    final name = h.local('r3').name;
    final r = await edit('r3', (r) => r.name = 'Phone edit');
    h.server.deleteRequest('r3');
    await h.svc.sync();
    await h.ws.rollback(LinkedKind.request, r.id);
    expect(h.ws.request(r.id)!.name, name);
    expect(h.ws.request(r.id)!.cloud!.state, CloudState.remoteDeleted);
  });

  test('collection and folder changes roll back too; a rollback without a stored copy waits for the sync', () async {
    await h.connectAndSync();
    final ws = h.ws;
    final col = ws.collections.single;
    final folder = ws.allFolders.first;
    final names = (col.name, folder.name);
    await ws.renameCollection(col.id, 'Renamed collection');
    await ws.renameFolder(folder.id, 'Renamed folder');
    expect((await ws.rollbackPreview(LinkedKind.folder, folder.id))!.changes.single.field, 'Name');
    expect(await ws.rollback(LinkedKind.folder, folder.id), RollbackResult.restored);
    expect(ws.folder(folder.id)!.name, names.$2);
    expect(ws.collections.single.name, 'Renamed collection');
    expect(await ws.rollback(LinkedKind.collection, col.id), RollbackResult.restored);
    expect(ws.collections.single.name, names.$1);

    // A change made before baselines of folders were stored.
    await ws.renameFolder(folder.id, 'Old change');
    await HiveService.to.openedBox(Boxes.apiPostman).delete(ApiWorkspace.baselineKey(folder.id));
    expect((await ws.rollbackPreview(LinkedKind.folder, folder.id))!.restorable, isFalse);
    expect(await ws.rollback(LinkedKind.folder, folder.id), RollbackResult.needsSync);
    await h.svc.sync();
    expect(ws.folder(folder.id)!.name, names.$2);
    expect(ws.folder(folder.id)!.cloud!.hasLocalChanges, isFalse);
    expect(h.server.writeAttempts, 0);
  });

  test('a phone-only request has nothing to roll back', () async {
    await h.ws.ensureLoaded();
    final c = await h.ws.createCollection('Mine');
    final r = await h.ws.saveRequest(ApiRequest(collectionId: c.id, name: 'Mine'));
    expect(await h.ws.rollbackPreview(LinkedKind.request, r.id), isNull);
    expect(await h.ws.rollback(LinkedKind.request, r.id), RollbackResult.notLinked);
    expect(h.ws.request(r.id)!.name, 'Mine');
  });

  test('a phone-only variable of a synced environment resolves, survives a sync and can be removed', () async {
    await h.connectAndSync();
    final ws = h.ws;
    final env = ws.environments.single;
    await ws.applyVariableChanges(env, {'phoneVar': 'p1'});
    h.server.touchEnvironment('e1');
    (h.server.environments['e1']!['values'] as List).firstWhere((x) => x['key'] == 'zip')['value'] = '010';
    await h.svc.sync();
    final v = ws.environment(env.id)!.variables.firstWhere((v) => v.key == 'phoneVar');
    expect(v.localValue, 'p1');
    expect(v.extra['removedInPostman'], isNull);
    await ws.setLocalValue(environmentId: env.id, variableId: v.id);
    expect(ws.environment(env.id)!.variables.where((v) => v.key == 'phoneVar'), isEmpty);
    expect(h.env.secure.data.values, isNot(contains('p1')));
  });
}
