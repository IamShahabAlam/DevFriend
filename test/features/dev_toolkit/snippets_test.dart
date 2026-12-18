import 'dart:convert';

import 'package:devfriend/routes/navigation.dart';
import 'package:devfriend/app/service/getx_service/hive_service.dart';
import 'package:devfriend/data/repositories/dev_toolkit/kit_prefs.dart';
import 'package:devfriend/data/repositories/dev_toolkit/snippet_repository.dart';
import 'package:devfriend/presentation/dev_toolkit/snippet_search_provider.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../helpers/test_app.dart';

void main() {
  late TestEnv env;

  setUp(() async => env = await TestEnv.bootServices());
  tearDown(() async => env.dispose());

  final repo = SnippetRepository.instance;

  test('snippets and their records survive a restart', () async {
    final s = await repo.save(title: 'Restart dev server', language: 'Bash', tags: [' dev ', 'local', 'DEV', ''], content: 'npm run dev', secret: false);
    expect(s.tags, ['dev', 'local'], reason: 'tags are trimmed and de-duplicated case-insensitively');
    env = await env.restart();
    final all = await repo.all();
    expect(all.single.title, 'Restart dev server');
    expect(all.single.content, 'npm run dev');
    final raw = Map<String, dynamic>.from((await HiveService.to.box(Boxes.snippets)).get(s.id) as Map);
    expect(raw['id'], s.id);
    expect(raw['schema'], 1);
    expect(DateTime.parse(raw['createdAt'] as String).isUtc, isTrue);
    expect(raw['updatedAt'], isA<String>());
  });

  test('a secret snippet keeps its value in secure storage, never in Hive', () async {
    const secret = 'sk_test_DEVFRIEND_0123456789';
    final s = await repo.save(title: 'Staging API key', language: 'Text', tags: ['staging'], content: secret, secret: true);
    expect(env.secure.data[SnippetRepository.secretKey(s.id)], secret);
    expect(SnippetRepository.secretKey(s.id), 'devfriend.secret.kit.${s.id}');
    final box = await HiveService.to.box(Boxes.snippets);
    final record = Map<String, dynamic>.from(box.get(s.id) as Map);
    expect(record['content'], '');
    expect(record['secretRef'], SnippetRepository.secretKey(s.id));
    expect(jsonEncode(record), isNot(contains(secret)));
    expect(record['hint'], isNot(contains('0123456789')));

    env = await env.restart();
    final loaded = (await repo.all()).single;
    expect(loaded.secret, isTrue);
    expect(loaded.content, '');
    expect(await repo.contentOf(loaded), secret);

    // Export leaves secret values out by default.
    final export = await repo.exportJson([loaded]);
    expect(export, isNot(contains(secret)));
    expect(await repo.exportJson([loaded], includeSecrets: true), contains(secret));

    // Making it non-secret removes the secure copy; deleting removes everything.
    await repo.save(id: loaded.id, title: loaded.title, language: loaded.language, tags: loaded.tags, content: 'now public', secret: false);
    expect(env.secure.data.containsKey(SnippetRepository.secretKey(loaded.id)), isFalse);
    await repo.save(id: loaded.id, title: loaded.title, language: loaded.language, tags: loaded.tags, content: secret, secret: true);
    await repo.delete(loaded.id);
    expect(env.secure.data.containsKey(SnippetRepository.secretKey(loaded.id)), isFalse);
    expect(await repo.all(), isEmpty);
  });

  test('global search matches title/tags/language and never returns secret contents', () async {
    await repo.save(title: 'Prod database URL', language: 'Text', tags: ['db'], content: 'postgres://user:hunter2@db.example.test/app', secret: true);
    await repo.save(title: 'List files', language: 'Bash', tags: ['shell'], content: 'ls -la', secret: false);
    final provider = SearchService.to.providers.whereType<SnippetSearchProvider>().single;

    expect(await provider.search('hunter2'), isEmpty);
    expect(await provider.search('postgres'), isEmpty);
    final hits = await provider.search('database');
    expect(hits.single.title, 'Prod database URL');
    expect(hits.single.badge, 'Secret');
    expect('${hits.single.title} ${hits.single.subtitle}', isNot(contains('hunter2')));
    expect((await provider.search('shell')).single.title, 'List files');
    expect(await provider.search(''), isEmpty);
  });

  test('validation and corrupt records', () async {
    expect(() => repo.save(title: ' ', language: '', tags: const [], content: 'x', secret: false), throwsArgumentError);
    expect(() => repo.save(title: 'x', language: '', tags: const [], content: '  ', secret: false), throwsArgumentError);
    final box = await HiveService.to.box(Boxes.snippets);
    await box.put('broken', {'id': 'other', 'title': 'x'});
    await box.put('also-broken', 'not a map');
    await repo.save(title: 'Good', language: '', tags: const [], content: 'ok', secret: false);
    expect((await repo.all()).map((s) => s.title), ['Good']);
  });

  test('tool preferences persist and reset per tool', () async {
    await KitPrefs.set('json', 'format', 'minify');
    await KitPrefs.set('json', 'sortKeys', true);
    await KitPrefs.set('calc', 'decimals', 3);
    env = await env.restart();
    expect(await KitPrefs.get<String>('json', 'format', 'pretty2'), 'minify');
    expect(await KitPrefs.get<double>('image', 'quality', 85), 85.0);
    await KitPrefs.clearTool('json');
    expect(await KitPrefs.get<bool>('json', 'sortKeys', false), isFalse);
    expect(await KitPrefs.get<int>('calc', 'decimals', 2), 3);
  });
}
