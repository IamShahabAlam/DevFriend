import 'dart:async';

import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../routes/app_pages.dart';
import '../../app/config/tokens.dart';
import '../../app/utils/custom_widgets/df_components.dart';
import '../../app/utils/custom_widgets/df_page.dart';
import 'api_home_view.dart';
import '../../data/repositories/api_lab/api_workspace.dart';
import '../../domain/api_lab/model.dart';
import 'widgets/variable_fields.dart';

/// API-S04 request search: name, method, raw URL, collection and folder names, with a method filter.
class ApiSearchController extends GetxController {
  final ws = ApiWorkspace.to;
  final query = ''.obs;
  final method = RxnString();
  final hits = <RequestHit>[].obs;
  final text = TextEditingController();
  Timer? _debounce;
  Worker? _worker;

  @override
  void onInit() {
    super.onInit();
    ws.ensureLoaded().then((_) => run());
    _worker = ever(ws.revision, (_) => run());
  }

  void onQuery(String s) {
    query.value = s;
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 150), run);
  }

  void clear() {
    text.clear();
    query.value = '';
    run();
  }

  void setMethod(String? m) {
    method.value = m;
    run();
  }

  void run() {
    if (!ws.isLoaded) return;
    final q = query.value.trim();
    hits.value = q.isEmpty && method.value == null ? const [] : ws.search(q, method: method.value);
  }

  @override
  void onClose() {
    _debounce?.cancel();
    _worker?.dispose();
    text.dispose();
    super.onClose();
  }
}

class ApiSearchBinding extends Bindings {
  @override
  void dependencies() => Get.lazyPut(() => ApiSearchController());
}

class ApiSearchView extends GetView<ApiSearchController> {
  const ApiSearchView({super.key});

  @override
  Widget build(BuildContext context) {
    final c = controller;
    return DfPage(
      title: 'Find requests',
      toolId: 'api.home',
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Obx(() => TextField(
                key: const ValueKey('api-search-field'),
                controller: c.text,
                autofocus: true,
                autocorrect: false,
                decoration: InputDecoration(
                  prefixIcon: const Icon(Icons.search_rounded, size: 20),
                  hintText: 'Name, path, method, folder…',
                  suffixIcon: c.query.value.isEmpty ? null : DfRowIcon(Icons.close_rounded, tooltip: 'Clear search', onPressed: c.clear),
                ),
                onChanged: c.onQuery,
              )),
          const SizedBox(height: 4),
          Obx(() => DfChoiceChips<String>(
                values: const ['All', ...standardMethods],
                selected: c.method.value ?? 'All',
                label: (m) => m,
                onSelected: (m) => c.setMethod(m == 'All' ? null : m),
              )),
          const SizedBox(height: 4),
          Obx(() {
            final hits = c.hits;
            if (c.query.value.trim().isEmpty && c.method.value == null) {
              return const DfEmptyState(icon: Icons.manage_search_rounded, title: 'Search your requests', message: 'Try a name, a path like /users, or pick a method.');
            }
            if (hits.isEmpty) {
              return const DfEmptyState(icon: Icons.search_off_rounded, title: 'No matching requests', message: 'Nothing has this name, path, method or folder.');
            }
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(padding: const EdgeInsets.only(bottom: 4), child: Text('${hits.length}${hits.length >= 200 ? '+' : ''} result${hits.length == 1 ? '' : 's'}', style: context.tt.bodySmall)),
                DfListGroup(children: [
                  for (final h in hits)
                    RequestTile(h.request, breadcrumb: h.breadcrumb, highlight: searchTerms(c.query.value), onTap: () => Get.toNamed<void>(PageNames.apiRequest, arguments: {'requestId': h.request.id})),
                ]),
              ],
            );
          }),
        ],
      ),
    );
  }
}
