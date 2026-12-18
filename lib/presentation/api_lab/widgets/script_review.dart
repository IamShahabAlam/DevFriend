import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../../app/utils/custom_functions/logger.dart';
import '../../../app/config/tokens.dart';
import '../../../app/utils/custom_widgets/df_components.dart';
import '../../../app/utils/custom_widgets/df_io.dart';
import '../../../data/repositories/api_lab/api_workspace.dart';
import '../../../domain/api_lab/model.dart';
import '../../../domain/api_lab/scripting/script_api.dart';
import '../../../data/services/api_lab/api_lab_service.dart';

/// Short description of the supported script subset (spec §9.8), shown next to script editors.
const String supportedScriptHelp =
    'Supported: pm.variables / environment / collectionVariables / globals (get, has, set, unset, replaceIn), '
    'pm.iterationData (read), pm.request (read), pm.response (code, status, responseTime, text(), json(), headers), '
    'pm.test, pm.expect (common Chai chains) and console.log/warn/error. Not available: pm.sendRequest, require, '
    'timers, setNextRequest, vault, cookies jar and request mutation. Scripts run in an isolated interpreter with a '
    '2 s limit and no network, file or device access.';

String analysisLabel(ScriptAnalysis a) {
  if (!a.parses) return 'Cannot run: ${a.syntaxError ?? 'syntax not supported'}';
  if (a.unsupportedApis.isNotEmpty) return 'Cannot run: uses ${a.unsupportedApis.join(', ')}';
  return a.mutatesVariables ? 'Supported · sets variables' : 'Supported';
}

/// Lists every script of a collection with its static analysis and the explicit per-collection consent
/// switch. Nothing is executed here.
Future<void> showScriptReview(BuildContext context, String collectionId) async {
  final ws = ApiWorkspace.to;
  final col = ws.collection(collectionId);
  if (col == null) return;
  final analyzer = ApiLabService.to.analyzer;
  final items = <(String, ApiEvent)>[
    for (final e in col.events.where((e) => e.hasCode)) ('Collection ${col.name}', e),
    for (final f in ws.allFolders.where((f) => f.collectionId == collectionId))
      for (final e in f.events.where((e) => e.hasCode)) ('Folder ${ws.breadcrumbOf(collectionId, f.id)}', e),
    for (final r in ws.allRequests.where((r) => r.collectionId == collectionId))
      for (final e in r.events.where((e) => e.hasCode)) (r.name, e),
  ];
  await showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    // Rebuilds when the workspace changes (the consent switch is saved there).
    builder: (c) => Obx(() {
      ws.revision.value;
      final enabled = ws.collection(collectionId)?.scriptsEnabled ?? false;
      return SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(c).height * 0.9),
          child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
            shrinkWrap: true,
            children: [
              Text('Scripts in ${col.name}', style: c.tt.titleMedium),
              const SizedBox(height: 8),
              Text(
                items.isEmpty ? 'This collection has no scripts.' : '${items.length} script${items.length == 1 ? '' : 's'}. Imported scripts never run automatically.',
                style: c.tt.bodyMedium,
              ),
              const SizedBox(height: 8),
              SwitchListTile(
                key: const ValueKey('api-scripts-consent'),
                contentPadding: EdgeInsets.zero,
                title: const Text('Allow scripts to run for this collection'),
                subtitle: Text(enabled ? 'Enabled: supported scripts run around each send' : 'Disabled: sending warns and asks for "Send without scripts"'),
                value: enabled,
                onChanged: (v) async {
                  if (v) {
                    final ok = await DfFeedback.confirm(
                      'Enable scripts?',
                      'Scripts from this collection will run in the sandbox before and after each request. They can read and change variables of this collection, the active environment and globals. Enable only for collections you trust.',
                      confirm: 'Enable scripts',
                    );
                    if (!ok) return;
                  }
                  try {
                    await ws.setScriptsEnabled(collectionId, v);
                  } catch (e) {
                    Logger.logs('Script consent change failed: $e');
                  }
                },
              ),
              const DfBanner(supportedScriptHelp, tone: DfTone.info),
              for (final (where, e) in items) ...[
                const SizedBox(height: 12),
                Builder(builder: (c) {
                  final a = analyzer.analyze(e.source);
                  return DfCard(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Wrap(
                          spacing: 8,
                          runSpacing: 4,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            DfStatusChip(e.isPreRequest ? 'Pre-request' : 'Post-response'),
                            DfStatusChip(a.supported ? 'Supported' : 'Unsupported', tone: a.supported ? DfTone.success : DfTone.warning),
                            if (e.disabled) const DfStatusChip('Disabled in source'),
                          ],
                        ),
                        const SizedBox(height: 6),
                        Text(where, style: c.tt.titleSmall),
                        Text(analysisLabel(a), style: c.tt.bodySmall),
                        const SizedBox(height: 6),
                        DfCodeBlock(e.source.length > 4000 ? '${e.source.substring(0, 4000)}\n…' : e.source),
                      ],
                    ),
                  );
                }),
              ],
            ],
          ),
        ),
      );
    }),
  );
}
