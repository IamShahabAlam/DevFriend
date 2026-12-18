import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../app/config/tool_registry.dart';
import '../app/service/service_handler/tool_usage_store.dart';

/// Opens tools through one place so recents are always recorded.
class AppNav {
  AppNav._();

  static Future<T?>? openTool<T>(ToolDef tool) {
    ToolUsageStore.to.markUsed(tool.id);
    return Get.toNamed<T>(tool.route, arguments: tool.arguments);
  }

  static Future<T?>? openToolId<T>(String id) {
    final t = ToolRegistry.byId(id);
    return t == null ? null : openTool<T>(t);
  }
}

/// A non-tool search result contributed by a module (API requests, saved profiles, places...).
class SearchHit {
  SearchHit({required this.title, required this.subtitle, required this.module, required this.icon, required this.onOpen, this.badge});
  final String title;
  final String subtitle;
  final String module;
  final IconData icon;
  final String? badge; // e.g. HTTP method
  final VoidCallback onOpen;
}

abstract class SearchProvider {
  /// Section title, e.g. "API requests".
  String get label;
  Future<List<SearchHit>> search(String query, {int limit = 20});
}

/// Global search: tool registry + module-contributed providers (all local, spec §3.2).
class SearchService extends GetxService {
  static SearchService get to => Get.find();

  final _providers = <SearchProvider>[];

  void register(SearchProvider p) {
    if (!_providers.contains(p)) _providers.add(p);
  }

  List<SearchProvider> get providers => List.unmodifiable(_providers);
}
