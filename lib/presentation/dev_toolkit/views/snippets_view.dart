import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../../app/service/data_events.dart';
import '../../../app/utils/custom_functions/logger.dart';
import '../../../app/service/getx_service/hive_service.dart';
import '../../../app/config/app_theme.dart';
import '../../../app/config/tokens.dart';
import '../../../app/utils/custom_functions/format.dart';
import '../../../app/utils/custom_widgets/df_components.dart';
import '../../../app/utils/custom_widgets/df_io.dart';
import '../../../app/utils/custom_widgets/df_local.dart';
import '../../../app/utils/custom_widgets/df_page.dart';
import '../../../data/repositories/dev_toolkit/snippet_repository.dart';
import 'kit_widgets.dart';

/// KIT-19 snippet library (KIT-S03): create/edit/delete/tag/search local snippets, copy and export.
/// Stored in the encrypted `snippets` box; "secret" snippets keep their content in OS secure storage.
/// Snippets are text only and are never executed.
class SnippetsController extends GetxController {
  final repo = SnippetRepository.instance;
  final items = <Snippet>[].obs;
  final loading = true.obs;
  final loadError = RxnString();
  final query = ''.obs;
  final tag = RxnString();
  final revealed = <String, String>{}.obs; // id -> secret content shown on explicit reveal
  final search = TextEditingController();
  StreamSubscription<Set<String>>? _sub;
  String? _openOnLoad;

  @override
  void onInit() {
    super.onInit();
    final args = Get.arguments;
    if (args is Map && args['open'] is String) _openOnLoad = args['open'] as String;
    _sub = DataEvents.changes.listen((boxes) {
      if (boxes.contains(Boxes.snippets)) load();
    });
    load();
  }

  Future<void> load() async {
    loading.value = true;
    loadError.value = null;
    try {
      items.assignAll(await repo.all());
      revealed.clear();
    } catch (e) {
      Logger.logs('SnippetsController.load: $e');
      loadError.value = 'Saved snippets could not be opened. Check Settings > Storage.';
    } finally {
      loading.value = false;
    }
  }

  /// Snippet id the view should open once (from global search).
  String? takeOpenRequest() {
    final id = _openOnLoad;
    _openOnLoad = null;
    return id;
  }

  List<String> get allTags {
    final seen = <String, String>{};
    for (final s in items) {
      for (final t in s.tags) {
        seen.putIfAbsent(t.toLowerCase(), () => t);
      }
    }
    return seen.values.toList()..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
  }

  List<Snippet> get visible => items.where((s) {
        if (tag.value != null && !s.tags.any((t) => t.toLowerCase() == tag.value!.toLowerCase())) return false;
        if (query.value.trim().isEmpty) return true;
        // Title/tags/language, plus content of non-secret snippets (secret content is never searched).
        if (SnippetRepository.matches(s, query.value)) return true;
        return !s.secret && s.content.toLowerCase().contains(query.value.trim().toLowerCase());
      }).toList();

  Future<String?> save({String? id, required String title, required String language, required String tags, required String content, required bool secret}) async {
    if (title.trim().isEmpty) return 'Enter a title.';
    if (content.trim().isEmpty) return 'Enter the snippet text.';
    try {
      await repo.save(id: id, title: title, language: language, tags: tags.split(','), content: content, secret: secret);
      await load();
      DfFeedback.toast('Snippet saved');
      return null;
    } catch (e) {
      Logger.logs('SnippetsController.save: $e');
      return 'The snippet could not be saved.';
    }
  }

  Future<void> delete(Snippet s) async {
    final ok = await DfFeedback.confirm('Delete snippet?', '"${s.title}" will be removed from this device${s.secret ? ', including its secure value' : ''}.', confirm: 'Delete', destructive: true);
    if (!ok) return;
    try {
      await repo.delete(s.id);
      await load();
      DfFeedback.toast('Snippet deleted');
    } catch (e) {
      Logger.logs('SnippetsController.delete: $e');
      DfFeedback.toast('The snippet could not be deleted.', error: true);
    }
  }

  Future<String?> contentOf(Snippet s) async {
    try {
      final v = await repo.contentOf(s);
      if (v == null) DfFeedback.toast('The secure value of this snippet is missing (secure storage was reset).', error: true);
      return v;
    } catch (e) {
      Logger.logs('SnippetsController.contentOf: $e');
      DfFeedback.toast('Secure storage could not be read.', error: true);
      return null;
    }
  }

  Future<void> copy(Snippet s) async {
    final v = await contentOf(s);
    if (v != null) await DfFeedback.copy(v, what: s.secret ? 'Secret snippet' : 'Snippet');
  }

  Future<void> toggleReveal(Snippet s) async {
    if (revealed.containsKey(s.id)) {
      revealed.remove(s.id);
      return;
    }
    final v = await contentOf(s);
    if (v != null) revealed[s.id] = v;
  }

  Future<void> export() async {
    final list = visible;
    if (list.isEmpty) {
      DfFeedback.toast('Nothing to export.');
      return;
    }
    var includeSecrets = false;
    if (list.any((s) => s.secret)) {
      includeSecrets = await DfFeedback.confirm(
        'Include secret values?',
        'Some snippets are marked secret. By default the export leaves their values out. Include them only if you will keep the file safe.',
        confirm: 'Include secrets',
        destructive: true,
      );
    }
    try {
      final json = await repo.exportJson(list, includeSecrets: includeSecrets);
      await KitFiles.saveCopy(Uint8List.fromList(utf8.encode(json)), 'devfriend-snippets.json', mime: 'application/json');
    } catch (e) {
      Logger.logs('SnippetsController.export: $e');
      DfFeedback.toast('The export failed.', error: true);
    }
  }

  @override
  void onClose() {
    _sub?.cancel();
    search.dispose();
    super.onClose();
  }
}

class SnippetsBinding implements Bindings {
  @override
  void dependencies() => Get.lazyPut(SnippetsController.new);
}

class SnippetsView extends GetView<SnippetsController> {
  const SnippetsView({super.key});

  Future<void> _edit(BuildContext context, [Snippet? s]) async {
    String? content;
    if (s != null) {
      content = await controller.contentOf(s);
      if (content == null && s.secret) content = '';
    }
    if (!context.mounted) return;
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      builder: (_) => _SnippetEditor(controller: controller, existing: s, initialContent: content ?? ''),
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = controller;
    return DfPage(
      title: 'Snippet library',
      toolId: 'kit.snippets',
      actions: [IconButton(tooltip: 'Export snippets', icon: const Icon(Icons.file_upload_outlined), onPressed: c.export)],
      bottom: DfPrimaryBar(children: [FilledButton.icon(onPressed: () => _edit(context), icon: const Icon(Icons.add_rounded), label: const Text('New snippet'))]),
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextField(
            controller: c.search,
            onChanged: (v) => c.query.value = v,
            decoration: const InputDecoration(hintText: 'Search snippets or tags…', prefixIcon: Icon(Icons.search_rounded)),
          ),
          const SizedBox(height: 12),
          Obx(() {
            final tags = c.allTags;
            if (tags.isEmpty) return const SizedBox.shrink();
            return Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: Wrap(spacing: 8, runSpacing: 8, children: [
                ChoiceChip(label: const Text('All tags'), selected: c.tag.value == null, onSelected: (_) => c.tag.value = null),
                for (final t in tags) ChoiceChip(label: Text(t), selected: c.tag.value == t, onSelected: (_) => c.tag.value = c.tag.value == t ? null : t),
              ]),
            );
          }),
          Obx(() {
            if (c.loading.value) return const Padding(padding: EdgeInsets.all(32), child: Center(child: CircularProgressIndicator(semanticsLabel: 'Loading snippets')));
            if (c.loadError.value != null) return KitError(c.loadError.value!, action: 'Try again', onAction: c.load);
            final open = c.takeOpenRequest();
            if (open != null) {
              final s = c.items.firstWhereOrNull((x) => x.id == open);
              if (s != null) WidgetsBinding.instance.addPostFrameCallback((_) => _edit(context, s));
            }
            if (c.items.isEmpty) {
              return DfEmptyState(icon: Icons.bookmark_border_rounded, title: 'No snippets', message: 'Save code, commands or text you reuse. Snippets stay on this device and are never executed.', action: 'Create snippet', onAction: () => _edit(context));
            }
            final list = c.visible;
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text('${c.items.length} saved ${c.items.length == 1 ? 'snippet' : 'snippets'}${list.length != c.items.length ? ' · ${list.length} shown' : ''}', style: context.tt.bodySmall),
                const SizedBox(height: 8),
                if (list.isEmpty)
                  DfEmptyState(icon: Icons.search_off_rounded, title: 'No matching snippet', message: 'Try another word or tag.', action: 'Clear search', onAction: () {
                    c.search.clear();
                    c.query.value = '';
                    c.tag.value = null;
                  }),
                for (final s in list) _SnippetCard(snippet: s, onEdit: () => _edit(context, s)),
                const SizedBox(height: 8),
                const DfBanner('Snippets are plain text. DevFriend never runs them as commands.', tone: DfTone.info),
              ],
            );
          }),
        ],
      ),
    );
  }
}

class _SnippetCard extends GetView<SnippetsController> {
  const _SnippetCard({required this.snippet, required this.onEdit});
  final Snippet snippet;
  final VoidCallback onEdit;

  @override
  Widget build(BuildContext context) {
    final s = snippet;
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: DfCard(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (s.secret) Padding(padding: const EdgeInsets.only(right: 6, top: 2), child: Icon(Icons.lock_rounded, size: 18, color: context.df.warning, semanticLabel: 'Secret')),
                Expanded(child: Text(s.title, style: context.tt.titleSmall)),
                if (s.language.isNotEmpty) Flexible(child: KitChip(s.language)),
              ],
            ),
            const SizedBox(height: 8),
            Obx(() {
              final revealedValue = controller.revealed[s.id]; // always read the observable (GetX requires it)
              final shown = s.secret ? revealedValue : s.content;
              return Container(
                width: double.infinity,
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(color: context.df.surfaceMuted, borderRadius: BorderRadius.circular(DfTokens.rSmall)),
                child: Text(
                  shown ?? '${s.hint ?? '••••'}  (hidden)',
                  maxLines: 5,
                  overflow: TextOverflow.ellipsis,
                  style: AppTheme.mono(context, size: 12),
                ),
              );
            }),
            if (s.tags.isNotEmpty) ...[
              const SizedBox(height: 8),
              Wrap(spacing: 6, runSpacing: 6, children: [for (final t in s.tags) KitChip('#$t', tone: DfTone.info)]),
            ],
            const SizedBox(height: 4),
            Text('Updated ${Format.relative(s.updatedAt)}', style: context.tt.bodySmall),
            Wrap(
              spacing: 4,
              children: [
                TextButton.icon(onPressed: () => controller.copy(s), icon: const Icon(Icons.copy_rounded, size: 18), label: const Text('Copy')),
                TextButton.icon(onPressed: onEdit, icon: const Icon(Icons.edit_outlined, size: 18), label: const Text('Edit')),
                if (s.secret)
                  Obx(() => TextButton.icon(
                        onPressed: () => controller.toggleReveal(s),
                        icon: Icon(controller.revealed.containsKey(s.id) ? Icons.visibility_off_outlined : Icons.visibility_outlined, size: 18),
                        label: Text(controller.revealed.containsKey(s.id) ? 'Hide' : 'Reveal'),
                      )),
                IconButton(tooltip: 'Delete ${s.title}', icon: Icon(Icons.delete_outline_rounded, color: context.df.error), onPressed: () => controller.delete(s)),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _SnippetEditor extends StatelessWidget {
  const _SnippetEditor({required this.controller, this.existing, required this.initialContent});
  final SnippetsController controller;
  final Snippet? existing;
  final String initialContent;

  Future<void> _save(BuildContext context, _SnippetEditorController c) async {
    final err = await c.save(controller, existing?.id);
    if (c.isClosed || !context.mounted) return;
    if (err == null) Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    return DfLocal<_SnippetEditorController>(
      create: () => _SnippetEditorController(existing, initialContent),
      builder: (c) => Padding(
        padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(existing == null ? 'New snippet' : 'Edit snippet', style: context.tt.titleLarge),
              const SizedBox(height: 12),
              if (existing == null) KitExampleButton(onPressed: c.loadExample),
              KitField(label: 'Title', child: TextField(key: const ValueKey('snippet.title'), controller: c.title, textCapitalization: TextCapitalization.sentences)),
              KitField(label: 'Language or type', child: TextField(key: const ValueKey('snippet.language'), controller: c.language, decoration: const InputDecoration(hintText: 'e.g. Bash, SQL, Dart, Text'))),
              KitField(label: 'Tags', help: 'Separate with commas.', child: TextField(key: const ValueKey('snippet.tags'), controller: c.tags, decoration: const InputDecoration(hintText: 'deploy, staging'))),
              DfTextArea(key: const ValueKey('snippet.content'), controller: c.content, label: 'Code or text', minLines: 4, maxLines: 12),
              KitSwitch(
                title: 'Secret',
                subtitle: 'Keeps the text in the device\'s secure storage (Keystore/Keychain); the list shows a masked hint and it is never searched.',
                value: c.secret,
                onChanged: c.setSecret,
              ),
              if (c.error != null) Padding(padding: const EdgeInsets.only(bottom: 8), child: DfBanner(c.error!, tone: DfTone.error)),
              FilledButton(onPressed: c.saving ? null : () => _save(context, c), child: Text(c.saving ? 'Saving…' : 'Save snippet')),
            ],
          ),
        ),
      ),
    );
  }
}

/// Local state of the snippet editor sheet: its fields, the secret switch and save status.
class _SnippetEditorController extends GetxController {
  _SnippetEditorController(this._existing, this._initialContent);
  final Snippet? _existing;
  final String _initialContent;
  late final TextEditingController title;
  late final TextEditingController language;
  late final TextEditingController tags;
  late final TextEditingController content;
  late bool secret;
  String? error;
  bool saving = false;

  @override
  void onInit() {
    super.onInit();
    title = TextEditingController(text: _existing?.title ?? '');
    language = TextEditingController(text: _existing?.language ?? '');
    tags = TextEditingController(text: _existing?.tags.join(', ') ?? '');
    content = TextEditingController(text: _initialContent);
    secret = _existing?.secret ?? false;
  }

  void setSecret(bool v) {
    secret = v;
    update();
  }

  /// Fictional example; it is only saved if the user taps Save.
  void loadExample() {
    title.text = 'Health check request';
    language.text = 'Bash';
    tags.text = 'api, example';
    content.text = 'curl -s https://api.example.test/health -H "Accept: application/json"';
    secret = false;
    error = null;
    update();
  }

  /// Saves through [snippets]; returns the error message, or null when it was saved.
  Future<String?> save(SnippetsController snippets, String? id) async {
    saving = true;
    error = null;
    update();
    final err = await snippets.save(id: id, title: title.text, language: language.text, tags: tags.text, content: content.text, secret: secret);
    if (isClosed) return err;
    if (err != null) {
      saving = false;
      error = err;
      update();
    }
    return err;
  }

  @override
  void onClose() {
    title.dispose();
    language.dispose();
    tags.dispose();
    content.dispose();
    super.onClose();
  }
}
