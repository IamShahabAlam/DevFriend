import 'dart:convert';

import '../../../app/utils/custom_functions/logger.dart';
import '../../../app/service/getx_service/hive_service.dart';
import '../../../app/utils/custom_functions/ids.dart';

/// KIT-19 snippet record (encrypted `snippets` box). Secret snippets keep their content in OS secure
/// storage (`devfriend.secret.kit.<uuid>`); the Hive record holds only that reference and a hint.
class Snippet {
  const Snippet({
    required this.id,
    required this.title,
    required this.language,
    required this.tags,
    required this.content,
    required this.secret,
    this.secretRef,
    this.hint,
    required this.createdAt,
    required this.updatedAt,
  });

  static const schema = 1;

  final String id;
  final String title;
  final String language; // free text, e.g. "Dart", "SQL", "Text"
  final List<String> tags;
  final String content; // empty for secret snippets
  final bool secret;
  final String? secretRef;
  final String? hint; // masked preview for secret snippets
  final DateTime createdAt;
  final DateTime updatedAt;

  Map<String, dynamic> toRecord() => {
        'id': id,
        'schema': schema,
        'title': title,
        'language': language,
        'tags': tags,
        'content': secret ? '' : content,
        'secret': secret,
        'secretRef': secret ? secretRef : null,
        'hint': secret ? hint : null,
        'createdAt': createdAt.toUtc().toIso8601String(),
        'updatedAt': updatedAt.toUtc().toIso8601String(),
      };

  /// Validates a stored record; returns null (and logs) when it is unusable.
  static Snippet? fromRecord(Object? key, Object? raw) {
    try {
      final m = Map<String, dynamic>.from(raw as Map);
      final id = m['id'] as String;
      if (id != key) throw const FormatException('key/id mismatch');
      final s = (m['schema'] as num?)?.toInt() ?? 1;
      if (s > schema) throw FormatException('unknown schema $s');
      final secret = m['secret'] == true;
      return Snippet(
        id: id,
        title: (m['title'] as String?)?.trim().isNotEmpty == true ? m['title'] as String : 'Untitled',
        language: (m['language'] as String?) ?? '',
        tags: [for (final t in (m['tags'] as List? ?? const [])) if (t is String && t.trim().isNotEmpty) t.trim()],
        content: secret ? '' : (m['content'] as String? ?? ''),
        secret: secret,
        secretRef: m['secretRef'] as String?,
        hint: m['hint'] as String?,
        createdAt: DateTime.parse(m['createdAt'] as String).toUtc(),
        updatedAt: DateTime.parse(m['updatedAt'] as String).toUtc(),
      );
    } catch (e) {
      Logger.logs('Skipping corrupt snippet record $key: $e');
      return null;
    }
  }

  static String maskHint(String value) {
    final v = value.trim();
    if (v.isEmpty) return '';
    if (v.length <= 4) return '••••';
    return '${v.substring(0, 2)}•••• (${v.length} chars)';
  }
}

class SnippetRepository {
  SnippetRepository._();
  static final SnippetRepository instance = SnippetRepository._();

  static String secretKey(String id) => 'devfriend.secret.kit.$id';

  static List<String> normalizeTags(Iterable<String> tags) {
    final seen = <String>{};
    final out = <String>[];
    for (final t in tags) {
      final v = t.trim().replaceAll(RegExp(r'\s+'), ' ');
      if (v.isEmpty || v.length > 40) continue;
      if (seen.add(v.toLowerCase())) out.add(v);
    }
    return out.take(20).toList();
  }

  Future<List<Snippet>> all() async {
    final box = await HiveService.to.box(Boxes.snippets);
    final out = <Snippet>[];
    for (final k in box.keys) {
      final s = Snippet.fromRecord(k, box.get(k));
      if (s != null) out.add(s);
    }
    out.sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
    return out;
  }

  Future<Snippet?> byId(String id) async {
    final box = await HiveService.to.box(Boxes.snippets);
    return Snippet.fromRecord(id, box.get(id));
  }

  /// Creates ([id] null) or updates a snippet. When [secret], [content] goes to secure storage.
  Future<Snippet> save({String? id, required String title, required String language, required List<String> tags, required String content, required bool secret}) async {
    final t = title.trim();
    if (t.isEmpty) throw ArgumentError('A title is required.');
    if (content.trim().isEmpty) throw ArgumentError('The snippet is empty.');
    final box = await HiveService.to.box(Boxes.snippets);
    final now = DateTime.now().toUtc();
    final existing = id == null ? null : Snippet.fromRecord(id, box.get(id));
    final sid = existing?.id ?? Ids.uuid();
    final secure = HiveService.to.secure;
    String? ref;
    if (secret) {
      ref = secretKey(sid);
      await secure.write(ref, content);
    } else if (existing?.secretRef != null) {
      await secure.delete(existing!.secretRef!); // no longer secret: remove the old secure copy
    }
    final s = Snippet(
      id: sid,
      title: t,
      language: language.trim(),
      tags: normalizeTags(tags),
      content: secret ? '' : content,
      secret: secret,
      secretRef: ref,
      hint: secret ? Snippet.maskHint(content) : null,
      createdAt: existing?.createdAt ?? now,
      updatedAt: now,
    );
    await box.put(sid, s.toRecord());
    return s;
  }

  /// The content of a snippet; for secret snippets it is read from secure storage (null if missing).
  Future<String?> contentOf(Snippet s) async {
    if (!s.secret) return s.content;
    if (s.secretRef == null) return null;
    return HiveService.to.secure.read(s.secretRef!);
  }

  Future<void> delete(String id) async {
    final box = await HiveService.to.box(Boxes.snippets);
    final s = Snippet.fromRecord(id, box.get(id));
    if (s?.secretRef != null) await HiveService.to.secure.delete(s!.secretRef!);
    await box.delete(id);
  }

  /// Export JSON. Secret values are excluded unless [includeSecrets] (the UI warns first).
  Future<String> exportJson(List<Snippet> snippets, {bool includeSecrets = false}) async {
    final items = <Map<String, dynamic>>[];
    for (final s in snippets) {
      final content = s.secret ? (includeSecrets ? await contentOf(s) : null) : s.content;
      items.add({
        'title': s.title,
        'language': s.language,
        'tags': s.tags,
        'secret': s.secret,
        'content': content ?? '',
        if (s.secret && !includeSecrets) 'note': 'Secret value not exported',
        'createdAt': s.createdAt.toIso8601String(),
        'updatedAt': s.updatedAt.toIso8601String(),
      });
    }
    return const JsonEncoder.withIndent('  ').convert({'format': 'devfriend.snippets', 'version': 1, 'exportedAt': DateTime.now().toUtc().toIso8601String(), 'snippets': items});
  }

  /// Search over title, tags and language only (never content, never secrets).
  static bool matches(Snippet s, String query) {
    final q = query.trim().toLowerCase();
    if (q.isEmpty) return true;
    final hay = [s.title, s.language, ...s.tags].join(' ').toLowerCase();
    return q.split(RegExp(r'\s+')).every(hay.contains);
  }
}
