import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../routes/navigation.dart';
import '../../routes/app_pages.dart';
import '../../data/repositories/api_lab/api_workspace.dart';

/// Global search contribution: request name, method, raw URL and breadcrumb (never header/body/secret
/// values). Results are labelled "API requests" so they are distinct from tool results (spec §3.2).
class ApiSearchProvider extends SearchProvider {
  @override
  String get label => 'API requests';

  @override
  Future<List<SearchHit>> search(String query, {int limit = 20}) async {
    if (query.trim().isEmpty) return const [];
    final ws = ApiWorkspace.to;
    await ws.ensureLoaded();
    if (!ws.isLoaded) return const [];
    return [
      for (final h in ws.search(query, limit: limit))
        SearchHit(
          title: h.request.name,
          subtitle: '${h.breadcrumb} · ${h.request.rawUrl}',
          module: 'API',
          icon: Icons.send_rounded,
          badge: h.request.method,
          onOpen: () => Get.toNamed<void>(PageNames.apiRequest, arguments: {'requestId': h.request.id}),
        ),
    ];
  }
}
