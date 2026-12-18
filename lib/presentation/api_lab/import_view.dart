import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../routes/app_pages.dart';
import '../../app/utils/custom_functions/logger.dart';
import '../../app/config/tokens.dart';
import '../../app/utils/custom_widgets/df_components.dart';
import '../../app/utils/custom_widgets/df_io.dart';
import '../../app/utils/custom_widgets/df_page.dart';
import '../../data/repositories/api_lab/api_workspace.dart';
import '../../domain/api_lab/import_sources.dart';
import '../../domain/api_lab/import_types.dart';
import 'widgets/api_widgets.dart';

enum ImportPhase { pick, parsing, preview, committing, done }

/// Inputs smaller than this are parsed on the UI isolate (fast); larger ones in a background isolate.
const int _isolateThreshold = 256 * 1024;

/// API-S02 import picker and review: JSON / YAML / ZIP files or pasted cURL / JSON / YAML text, preview
/// with counts and warnings, Keep both / Replace / Skip per conflict, staged commit with progress and cancel.
class ImportController extends GetxController {
  final ws = ApiWorkspace.to;
  final phase = ImportPhase.pick.obs;
  final error = RxnString();
  final progress = 0.0.obs;
  final bundle = Rxn<ImportBundle>();
  final plan = <ImportPlanItem>[].obs;
  final globalsChoice = GlobalsChoice.mergeKeepExisting.obs;
  final result = Rxn<ImportResult>();
  final rev = 0.obs;
  final paste = TextEditingController();
  ImportCancel? _cancel;
  int _parseToken = 0;

  @override
  void onInit() {
    super.onInit();
    ws.ensureLoaded();
  }

  Future<void> pickFiles() async {
    try {
      final r = await FilePicker.platform.pickFiles(allowMultiple: true, withData: true, type: FileType.any);
      if (r == null || r.files.isEmpty) return;
      final sources = <ImportSource>[];
      for (final f in r.files) {
        final bytes = f.bytes ?? (f.path == null ? null : await File(f.path!).readAsBytes());
        if (bytes != null) sources.add(ImportSource(f.name, bytes));
      }
      await parse(sources);
    } catch (e) {
      Logger.logs('Import pick failed: $e');
      error.value = 'The files could not be read.';
    }
  }

  Future<void> reviewPaste() async {
    final t = paste.text.trim();
    if (t.isEmpty) {
      error.value = 'Paste a cURL command, Postman JSON or an OpenAPI document first.';
      return;
    }
    await parse([ImportSource(t.toLowerCase().startsWith('curl') ? 'pasted cURL' : 'pasted text', utf8.encode(t))]);
  }

  /// Detects and converts [sources]. A cancelled parse is discarded (active data is never touched by it).
  Future<void> parse(List<ImportSource> sources) async {
    error.value = null;
    phase.value = ImportPhase.parsing;
    final token = ++_parseToken;
    try {
      await ws.ensureLoaded();
      final size = sources.fold<int>(0, (n, s) => n + s.bytes.length);
      final b = size < _isolateThreshold ? parseImportSources(sources) : await Isolate.run(() => parseImportSources(sources));
      if (token != _parseToken) return;
      bundle.value = b;
      plan.assignAll(ws.planImport(b));
      phase.value = ImportPhase.preview;
    } on ImportLimitException catch (e) {
      if (token != _parseToken) return;
      error.value = e.message;
      phase.value = ImportPhase.pick;
    } on ImportFormatException catch (e) {
      if (token != _parseToken) return;
      error.value = e.message;
      phase.value = ImportPhase.pick;
    } catch (e) {
      if (token != _parseToken) return;
      Logger.logs('Import parse failed: $e');
      error.value = 'The files could not be imported: $e';
      phase.value = ImportPhase.pick;
    }
  }

  void cancelParse() {
    _parseToken++;
    phase.value = ImportPhase.pick;
  }

  Future<void> commit() async {
    if (plan.where((p) => p.selected && p.choice != ConflictChoice.skip).isEmpty) {
      error.value = 'Nothing is selected to import.';
      return;
    }
    error.value = null;
    phase.value = ImportPhase.committing;
    progress.value = 0;
    final cancel = _cancel = ImportCancel();
    try {
      result.value = await ws.commitImport(plan, globalsChoice: globalsChoice.value, cancel: cancel, onProgress: (p) => progress.value = p);
      phase.value = ImportPhase.done;
    } on ImportCancelledException {
      error.value = 'Import cancelled. Nothing was changed.';
      phase.value = ImportPhase.preview;
    } catch (e) {
      Logger.logs('Import commit failed: $e');
      error.value = 'The import failed and was rolled back: $e';
      phase.value = ImportPhase.preview;
    } finally {
      _cancel = null;
    }
  }

  void cancelCommit() => _cancel?.cancel();

  void reset() {
    bundle.value = null;
    plan.clear();
    result.value = null;
    error.value = null;
    phase.value = ImportPhase.pick;
  }
}

class ImportBinding extends Bindings {
  @override
  void dependencies() => Get.lazyPut(() => ImportController());
}

class ImportView extends GetView<ImportController> {
  const ImportView({super.key});

  @override
  Widget build(BuildContext context) {
    final c = controller;
    return Obx(() {
      final phase = c.phase.value;
      c.rev.value;
      return PopScope(
        canPop: phase != ImportPhase.committing,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop) DfFeedback.toast('Cancel the import first');
        },
        child: DfPage(
          title: 'Import',
          toolId: 'api.import',
          bottom: switch (phase) {
            ImportPhase.preview => DfPrimaryBar(children: [
                OutlinedButton(onPressed: c.reset, child: const Text('Start over')),
                FilledButton(key: const ValueKey('api-import-commit'), onPressed: c.commit, child: const Text('Import')),
              ]),
            ImportPhase.committing => DfPrimaryBar(children: [OutlinedButton(key: const ValueKey('api-import-cancel'), onPressed: c.cancelCommit, child: const Text('Cancel import'))]),
            _ => null,
          },
          body: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (c.error.value != null) Padding(padding: const EdgeInsets.only(bottom: 12), child: DfBanner(c.error.value!, tone: DfTone.error)),
              ...switch (phase) {
                ImportPhase.pick => _pick(context),
                ImportPhase.parsing => [
                    const SizedBox(height: 24),
                    const Center(child: CircularProgressIndicator()),
                    const SizedBox(height: 12),
                    const Text('Reading and checking the files…', textAlign: TextAlign.center),
                    TextButton(onPressed: c.cancelParse, child: const Text('Cancel')),
                  ],
                ImportPhase.preview => _preview(context),
                ImportPhase.committing => [
                    const SizedBox(height: 16),
                    LinearProgressIndicator(value: c.progress.value),
                    const SizedBox(height: 8),
                    Text('Importing… ${(c.progress.value * 100).round()}%', textAlign: TextAlign.center),
                    const SizedBox(height: 8),
                    Text('Records are staged first; cancelling removes everything added so far.', style: context.tt.bodySmall, textAlign: TextAlign.center),
                  ],
                ImportPhase.done => _done(context),
              },
            ],
          ),
        ),
      );
    });
  }

  List<Widget> _pick(BuildContext context) {
    final c = controller;
    return [
      DfCard(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text('Import your API workspace', style: context.tt.titleMedium),
            const SizedBox(height: 6),
            Text('Postman collections (v2.0/v2.1), environment and globals files, OpenAPI 3.0/3.1 or Swagger 2.0 (JSON or YAML) and ZIP archives of those files. Content is detected from the file, not its name.', style: context.tt.bodyMedium),
            const SizedBox(height: 12),
            FilledButton.icon(key: const ValueKey('api-import-pick'), onPressed: c.pickFiles, icon: const Icon(Icons.upload_file_rounded), label: const Text('Choose files')),
          ],
        ),
      ),
      const SizedBox(height: 12),
      DfCard(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            DfTextArea(controller: c.paste, label: 'Or paste cURL / JSON / YAML', hint: 'curl -X GET "https://api.example.com/v1/users" -H "Accept: application/json"', minLines: 3, maxLines: 10),
            const SizedBox(height: 8),
            OutlinedButton(key: const ValueKey('api-import-review'), onPressed: c.reviewPaste, child: const Text('Review')),
            const SizedBox(height: 6),
            Text('cURL commands are parsed, never executed. @file references need an explicit file choice later.', style: context.tt.bodySmall),
          ],
        ),
      ),
      const SizedBox(height: 12),
      DfListGroup(children: [
        DfTile(
          title: 'Portable workspace backup',
          subtitle: 'Back up or restore everything as .devfriend.zip',
          icon: Icons.archive_rounded,
          module: 'API',
          onTap: () => Get.toNamed<void>(PageNames.backup),
        ),
      ]),
      const SizedBox(height: 12),
      const DfAdvancedSection(
        title: 'How to export from Postman',
        children: [
          Text('Collection: ••• next to the collection → Export → Collection v2.1.\nEnvironment: Environments → ••• → Export.\nGlobals: Environments → Globals → ••• → Export.\nData dump: Settings → Data → Export data (ZIP). No Postman account or cloud access is used by DevFriend.'),
        ],
      ),
    ];
  }

  List<Widget> _preview(BuildContext context) {
    final c = controller;
    final b = c.bundle.value!;
    final warnings = b.allWarnings;
    final hasGlobals = c.plan.any((p) => p.source.environment?.environment.isGlobals ?? false);
    return [
      DfCard(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Wrap(spacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
              Text('Import review', style: context.tt.titleMedium),
              DfStatusChip(b.isEmpty ? 'Nothing to import' : 'Ready', tone: b.isEmpty ? DfTone.warning : DfTone.success),
            ]),
            const SizedBox(height: 12),
            LayoutBuilder(builder: (context, box) {
              final w = box.maxWidth < 360 ? box.maxWidth : (box.maxWidth - 8) / 2;
              Widget s(String l, int v, [String? k]) => SizedBox(width: w, child: DfStatTile(key: k == null ? null : ValueKey(k), label: l, value: '$v'));
              return Wrap(spacing: 8, runSpacing: 8, children: [
                s('Collections', b.collections.length, 'api-count-collections'),
                s('Folders', b.folderCount),
                s('Requests', b.requestCount, 'api-count-requests'),
                s('Environments', b.environments.length, 'api-count-envs'),
                s('Globals files', b.globals.length),
                s('Scripts (disabled)', b.scriptCount),
                s('Unsupported auth', b.unsupportedAuthCount),
                s('Missing secrets', b.secretWarningCount),
                s('Errors / skipped', b.errorCount),
              ]);
            }),
          ],
        ),
      ),
      if (b.scriptCount > 0)
        const Padding(
          padding: EdgeInsets.only(top: 12),
          child: DfBanner('Scripts are imported but disabled. Review them in the collection and enable them explicitly if you trust the source.', tone: DfTone.info),
        ),
      if (b.skipped.isNotEmpty) ...[
        const DfSectionHeader('Skipped files'),
        DfListGroup(children: [for (final s in b.skipped) DfTile(title: s.fileName, subtitle: s.skippedReason ?? 'Skipped', icon: Icons.block_rounded, module: 'API')]),
      ],
      if (c.plan.isNotEmpty) const DfSectionHeader('Items'),
      for (final p in c.plan) _item(context, p),
      if (hasGlobals) ...[
        const DfSectionHeader('Globals conflicts'),
        DfChoiceChips<GlobalsChoice>(
          values: GlobalsChoice.values,
          selected: c.globalsChoice.value,
          label: (g) => switch (g) {
            GlobalsChoice.mergeKeepExisting => 'Add new, keep existing',
            GlobalsChoice.replaceConflicting => 'Replace conflicting',
            GlobalsChoice.skip => 'Skip globals',
          },
          onSelected: (g) => c.globalsChoice.value = g,
        ),
      ],
      if (warnings.isNotEmpty)
        Padding(
          padding: const EdgeInsets.only(top: 16),
          child: DfAdvancedSection(
            title: 'Compatibility report',
            summary: '${warnings.length} note${warnings.length == 1 ? '' : 's'}',
            children: [
              for (final w in warnings.take(200))
                Padding(
                  padding: const EdgeInsets.only(bottom: 6),
                  child: DfBanner(w.toString(), tone: switch (w.severity) { ImportSeverity.error => DfTone.error, ImportSeverity.warning => DfTone.warning, ImportSeverity.info => DfTone.info }),
                ),
              if (warnings.length > 200) Text('…and ${warnings.length - 200} more.', style: context.tt.bodySmall),
            ],
          ),
        ),
    ];
  }

  Widget _item(BuildContext context, ImportPlanItem p) {
    final c = controller;
    final s = p.source;
    final ic = s.collection;
    final ie = s.environment;
    final details = ic != null
        ? '${ic.requests.length} requests · ${ic.folders.length} folders${ic.scriptCount > 0 ? ' · ${ic.scriptCount} scripts' : ''}${ic.unsupportedAuthCount > 0 ? ' · ${ic.unsupportedAuthCount} unsupported auth' : ''}'
        : '${ie!.environment.variables.length} variables${ie.missingSecretCount > 0 ? ' · ${ie.missingSecretCount} missing secrets' : ''}${ie.disabledCount > 0 ? ' · ${ie.disabledCount} disabled' : ''}';
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: DfCard(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Checkbox(
                  value: p.selected,
                  semanticLabel: 'Import ${p.title}',
                  onChanged: (v) {
                    p.selected = v ?? true;
                    c.rev.value++;
                  },
                ),
                Expanded(child: Text(p.title, style: context.tt.titleSmall)),
              ],
            ),
            Padding(
              padding: const EdgeInsets.only(left: 12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text('${sourceKindLabel(s.kind)} · ${s.fileName}', style: context.tt.bodySmall),
                  Text(details, style: context.tt.bodySmall),
                  if (s.requiredFiles.isNotEmpty) Text('Needs files you must choose later: ${s.requiredFiles.join(', ')}', style: context.tt.bodySmall?.copyWith(color: context.df.warning)),
                  if (p.conflictReason != null) ...[
                    const SizedBox(height: 6),
                    DfBanner(p.conflictReason!, tone: DfTone.warning),
                    if (p.conflictId != null) ...[
                      const SizedBox(height: 6),
                      DfChoiceChips<ConflictChoice>(
                        values: ConflictChoice.values,
                        selected: p.choice,
                        label: conflictChoiceLabel,
                        onSelected: (v) {
                          p.choice = v;
                          c.rev.value++;
                        },
                      ),
                    ],
                  ],
                  if (s.kind == SourceKind.curl && ic != null && ic.requests.isNotEmpty) ...[
                    const SizedBox(height: 6),
                    Row(children: [MethodBadge(ic.requests.first.method), const SizedBox(width: 8), Expanded(child: Text(ic.requests.first.rawUrl, style: context.tt.bodySmall))]),
                    Align(
                      alignment: Alignment.centerLeft,
                      child: TextButton.icon(
                        onPressed: () {
                          final r = ic.requests.first.copy()
                            ..collectionId = null
                            ..folderId = null;
                          Get.toNamed<void>(PageNames.apiRequest, arguments: {'request': r});
                        },
                        icon: const Icon(Icons.open_in_new_rounded),
                        label: const Text('Open in editor without saving'),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  List<Widget> _done(BuildContext context) {
    final r = controller.result.value!;
    return [
      DfBanner(
        'Imported ${r.collections} collection${r.collections == 1 ? '' : 's'} (${r.requests} requests, ${r.folders} folders), ${r.environments} environment${r.environments == 1 ? '' : 's'}${r.globals > 0 ? ', globals' : ''}.${r.replaced > 0 ? ' Replaced ${r.replaced}.' : ''}${r.skipped > 0 ? ' Skipped ${r.skipped}.' : ''}',
        tone: DfTone.success,
        title: 'Import complete',
      ),
      const SizedBox(height: 12),
      Wrap(spacing: 12, runSpacing: 8, children: [
        FilledButton(onPressed: () => Get.previousRoute == PageNames.api ? Get.back<void>() : Get.offNamed<void>(PageNames.api), child: const Text('Open API Lab')),
        OutlinedButton(onPressed: () => Get.offNamed<void>(PageNames.apiEnvironments), child: const Text('Environments')),
        TextButton(onPressed: controller.reset, child: const Text('Import more')),
      ]),
    ];
  }
}
