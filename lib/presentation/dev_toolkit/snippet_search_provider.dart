import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../routes/navigation.dart';
import '../../routes/app_pages.dart';
import '../../data/repositories/dev_toolkit/snippet_repository.dart';

/// Global search contribution: snippet title, tags and language (never content or secret values).
class SnippetSearchProvider implements SearchProvider {
  @override
  String get label => 'Snippets';

  @override
  Future<List<SearchHit>> search(String query, {int limit = 20}) async {
    if (query.trim().isEmpty) return const [];
    final all = await SnippetRepository.instance.all();
    return [
      for (final s in all.where((s) => SnippetRepository.matches(s, query)).take(limit))
        SearchHit(
          title: s.title,
          subtitle: [if (s.language.isNotEmpty) s.language, ...s.tags].join(' · ').ifEmpty('Snippet'),
          module: 'KIT',
          icon: s.secret ? Icons.lock_rounded : Icons.bookmark_rounded,
          badge: s.secret ? 'Secret' : null,
          onOpen: () => Get.toNamed(PageNames.kitSnippets, arguments: {'open': s.id}),
        ),
    ];
  }
}

extension on String {
  String ifEmpty(String other) => isEmpty ? other : this;
}
