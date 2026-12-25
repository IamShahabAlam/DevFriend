import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../routes/app_pages.dart';
import '../../app/utils/custom_functions/logger.dart';
import '../../app/config/app_theme.dart';
import '../../app/config/tokens.dart';
import '../../app/utils/custom_functions/format.dart';
import '../../app/utils/custom_widgets/df_components.dart';
import '../../app/utils/custom_widgets/df_io.dart';
import '../../app/utils/custom_widgets/df_page.dart';
import '../../data/repositories/api_lab/api_workspace.dart';
import '../../domain/api_lab/model.dart';
import '../../domain/api_lab/request_builder.dart' show splitDisplayUrl;
import 'postman_view.dart';
import '../../data/services/api_lab/postman_service.dart';
import 'widgets/api_widgets.dart';
import 'widgets/postman_widgets.dart';
import 'widgets/variable_fields.dart';

/// API-S01 Collections home.
class ApiHomeController extends GetxController {
  final ws = ApiWorkspace.to;

  @override
  void onInit() {
    super.onInit();
    ws.ensureLoaded();
    PostmanService.to.restore();
  }

  Future<void> createCollection(BuildContext context) async {
    final name = await promptText(context, title: 'New collection', confirm: 'Create');
    if (name == null) return;
    try {
      final c = await ws.createCollection(name);
      Get.toNamed<void>(PageNames.apiCollection, arguments: {'collectionId': c.id});
    } catch (e) {
      Logger.logs('Create collection failed: $e');
      DfFeedback.toast('Could not create the collection', error: true);
    }
  }

  /// The Postman entry: import from file, or connect (then continue on the Postman screen).
  Future<void> openPostman(BuildContext context) async {
    final pm = PostmanService.to;
    await pm.restore();
    if (!context.mounted) return;
    if (pm.connected) {
      Get.toNamed<void>(PageNames.apiPostman);
      return;
    }
    final o = await showPostmanSheet(context);
    if (o == null) return;
    Get.toNamed<void>(PageNames.apiPostman, arguments: {'select': o.needsSelection});
  }

  void openRequest(ApiRequest r) => Get.toNamed<void>(PageNames.apiRequest, arguments: {'requestId': r.id});
}

class ApiHomeBinding extends Bindings {
  @override
  void dependencies() => Get.lazyPut(() => ApiHomeController());
}

class ApiHomeView extends GetView<ApiHomeController> {
  const ApiHomeView({super.key});

  @override
  Widget build(BuildContext context) {
    final ws = controller.ws;
    return DfPage(
      title: 'API Lab',
      toolId: 'api.home',
      body: Obx(() {
        ws.revision.value;
        if (ws.loading.value && !ws.isLoaded) {
          return const Padding(padding: EdgeInsets.all(32), child: Center(child: CircularProgressIndicator()));
        }
        if (ws.loadError.value != null) {
          return DfEmptyState(icon: Icons.error_outline_rounded, title: 'API Lab data could not be opened', message: ws.loadError.value!, action: 'Retry', onAction: ws.reload);
        }
        if (!ws.isLoaded) return const SizedBox.shrink();
        final cols = ws.collections;
        final drafts = ws.newRequestDrafts;
        final favs = ws.favorites;
        final recents = ws.recents;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Wrap(
              spacing: 8,
              children: [
                OutlinedButton.icon(
                  key: const ValueKey('api-home-import'),
                  onPressed: () => Get.toNamed<void>(PageNames.apiImport),
                  icon: const Icon(Icons.file_download_rounded),
                  label: const Text('Import'),
                ),
                OutlinedButton.icon(
                  key: const ValueKey('api-home-postman'),
                  onPressed: () => controller.openPostman(context),
                  icon: const Icon(Icons.cloud_sync_rounded),
                  label: const Text('Postman'),
                ),
                FilledButton.icon(
                  key: const ValueKey('api-home-new'),
                  onPressed: () => Get.toNamed<void>(PageNames.apiRequest),
                  icon: const Icon(Icons.add_rounded),
                  label: const Text('New request'),
                ),
              ],
            ),
            const SizedBox(height: 4),
            Semantics(
              button: true,
              label: 'Search requests',
              child: InkWell(
                key: const ValueKey('api-home-search'),
                borderRadius: BorderRadius.circular(DfTokens.rMedium),
                onTap: () => Get.toNamed<void>(PageNames.apiSearch),
                child: Container(
                  constraints: const BoxConstraints(minHeight: 44),
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                  decoration: BoxDecoration(color: context.df.surface, border: Border.all(color: context.df.border), borderRadius: BorderRadius.circular(DfTokens.rMedium)),
                  child: Row(children: [
                    Icon(Icons.search_rounded, color: context.df.textMuted),
                    const SizedBox(width: 8),
                    Expanded(child: Text('Search collections, requests, URLs…', style: context.tt.bodyMedium?.copyWith(color: context.df.textMuted))),
                  ]),
                ),
              ),
            ),
            const SizedBox(height: 4),
            Wrap(spacing: 6, children: [
              const EnvChip(),
              for (final (label, icon, route) in const [('Environments', Icons.tune_rounded, PageNames.apiEnvironments), ('Runner', Icons.playlist_play_rounded, PageNames.apiRunner), ('History', Icons.history_rounded, PageNames.apiHistory)])
                ActionChip(key: ValueKey('api-home-${label.toLowerCase()}'), avatar: Icon(icon, size: 18), label: Text(label), onPressed: () => Get.toNamed<void>(route)),
            ]),
            if (drafts.isNotEmpty) ...[
              const DfSectionHeader('Unsaved drafts'),
              DfListGroup(children: [
                for (final d in drafts.take(5))
                  DfTile(
                    title: d.$2,
                    subtitle: 'Draft · ${DateTime.tryParse(d.$3) == null ? '' : Format.relative(DateTime.parse(d.$3))}',
                    icon: Icons.edit_note_rounded,
                    module: 'API',
                    onTap: () => Get.toNamed<void>(PageNames.apiRequest, arguments: {'draftId': d.$1}),
                  ),
              ]),
            ],
            DfSectionHeader('Collections', action: '+ New', onAction: () => controller.createCollection(context)),
            if (cols.isEmpty)
              DfCard(
                child: DfEmptyState(
                  key: const ValueKey('api-empty'),
                  icon: Icons.folder_open_rounded,
                  title: 'No collections yet',
                  message: 'Import a Postman collection, OpenAPI file or cURL command, or start with a new request.',
                  action: 'Import',
                  onAction: () => Get.toNamed<void>(PageNames.apiImport),
                ),
              ),
            if (cols.isEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: OutlinedButton.icon(
                  key: const ValueKey('api-empty-postman'),
                  onPressed: () => controller.openPostman(context),
                  icon: const Icon(Icons.cloud_sync_rounded),
                  label: const Text('Postman: import files or connect'),
                ),
              )
            else
              DfListGroup(children: [
                for (final c in cols)
                  DfTile(
                    key: ValueKey('api-col-${c.id}'),
                    title: c.name,
                    subtitle: '${Format.count(ws.requestCount(c.id), 'request')} · ${Format.count(ws.folderCount(c.id), 'folder')}${c.cloud == null ? '' : ' · Postman: ${cloudStateOf(c.cloud).$1}'}',
                    icon: Icons.folder_special_rounded,
                    module: 'API',
                    onTap: () => Get.toNamed<void>(PageNames.apiCollection, arguments: {'collectionId': c.id}),
                  ),
              ]),
            if (favs.isNotEmpty) ...[
              const DfSectionHeader('Favorites'),
              DfListGroup(children: [for (final r in favs.take(10)) RequestTile(r, onTap: () => controller.openRequest(r))]),
            ],
            if (recents.isNotEmpty) ...[
              const DfSectionHeader('Recently used'),
              DfListGroup(children: [for (final r in recents.take(5)) RequestTile(r, onTap: () => controller.openRequest(r))]),
            ],
          ],
        );
      }),
    );
  }
}

/// A request row: method, name and path, then host and location. [highlight] marks search matches.
class RequestTile extends StatelessWidget {
  const RequestTile(this.request, {super.key, this.onTap, this.trailing, this.breadcrumb, this.highlight = const []});
  final ApiRequest request;
  final VoidCallback? onTap;
  final Widget? trailing;

  /// Location text; empty hides it where the location is obvious.
  final String? breadcrumb;
  final List<String> highlight;

  @override
  Widget build(BuildContext context) {
    final crumb = breadcrumb ?? ApiWorkspace.to.breadcrumb(request);
    final (origin, path) = splitDisplayUrl(request.rawUrl);
    final where = [if (origin.isNotEmpty) origin, if (crumb.isNotEmpty) crumb].join('  ·  ');
    return ListTile(
      contentPadding: const EdgeInsets.symmetric(horizontal: 12),
      onTap: onTap,
      title: Wrap(
        spacing: 8,
        runSpacing: 2,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [MethodBadge(request.method), Text.rich(highlightSpan(context, request.name, highlight), style: context.tt.titleSmall), ?cloudAttentionChip(request)],
      ),
      subtitle: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const SizedBox(height: 2),
          Text.rich(
            highlightSpan(context, path.isEmpty ? 'No URL' : path, highlight),
            key: ValueKey('api-path-${request.id}'),
            style: AppTheme.mono(context, size: 12.5, color: context.df.text),
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
          ),
          if (where.isNotEmpty) Text.rich(highlightSpan(context, where, highlight), style: context.tt.bodySmall, maxLines: 1, overflow: TextOverflow.ellipsis),
        ],
      ),
      trailing: trailing ?? (request.favorite ? Icon(Icons.star_rounded, color: context.df.warning, semanticLabel: 'Favorite') : null),
    );
  }
}
