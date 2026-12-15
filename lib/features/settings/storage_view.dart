import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../app/backup/backup_service.dart';
import '../../app/data_events.dart';
import '../../app/stores/settings_store.dart';
import '../../app/stores/tool_usage_store.dart';
import '../../core/sessions/session_manager.dart';
import '../../core/storage/hive_service.dart';
import '../../core/utils/format.dart';
import '../../core/widgets/df_components.dart';
import '../../core/widgets/df_io.dart';
import '../../core/widgets/df_page.dart';

/// Storage & history: per-module usage, clear history, delete module data, storage recovery and
/// Reset all local data (spec §4.3).
class StorageView extends StatefulWidget {
  const StorageView({super.key});

  @override
  State<StorageView> createState() => _StorageViewState();
}

class _StorageViewState extends State<StorageView> {
  Map<String, int>? _usage;

  static const _historyBoxes = {
    'Recent tools': Boxes.toolUsage,
    'Speed-test history': Boxes.networkHistory,
    'API history': Boxes.apiHistory,
    'API runner reports': Boxes.apiRunnerRuns,
    'Color history': Boxes.uiColorHistory,
  };

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final u = await HiveService.to.usage();
    if (mounted) setState(() => _usage = u);
  }

  int _moduleBytes(String module) => (Boxes.byModule[module] ?? const []).fold(0, (sum, b) => sum + ((_usage?[b] ?? 0).clamp(0, 1 << 62)));

  Future<void> _clearHistory(String label, String box) async {
    if (!await DfFeedback.confirm('Clear $label?', 'This removes $label stored on this device.', confirm: 'Clear', destructive: true)) return;
    if (box == Boxes.toolUsage) {
      await ToolUsageStore.to.clearRecent(); // keep favorites and quick actions
    } else {
      await BackupService.to.deleteReferencedFiles(box);
      await (await HiveService.to.box(box)).clear();
    }
    DataEvents.notify([box]);
    DfFeedback.toast('$label cleared');
    _load();
  }

  Future<void> _deleteModule(String module) async {
    if (!await DfFeedback.confirm('Delete $module data?', 'All saved $module data on this device will be permanently deleted. Exported backups are not affected.', confirm: 'Delete', destructive: true)) {
      return;
    }
    for (final b in Boxes.byModule[module]!) {
      await BackupService.to.deleteReferencedFiles(b);
      if (b == Boxes.appSettings || b == Boxes.toolUsage) {
        await (await HiveService.to.box(b)).clear();
      } else {
        await HiveService.to.deleteBox(b);
      }
    }
    DataEvents.notify(Boxes.byModule[module]!);
    DfFeedback.toast('$module data deleted');
    _load();
  }

  Future<void> _resetAll() async {
    if (!await DfFeedback.confirm(
      'Reset all local data?',
      'Stops every running session, then deletes all collections, environments, profiles, routes, colors, snippets, history, settings and encryption keys on this device. This cannot be undone.',
      confirm: 'Reset everything',
      destructive: true,
    )) {
      return;
    }
    final errors = await SessionManager.to.stopAll();
    for (final b in Boxes.all) {
      await BackupService.to.deleteReferencedFiles(b);
    }
    await HiveService.to.resetAll();
    await DfFeedback.cleanTemp();
    DataEvents.notify(Boxes.all);
    await SettingsStore.to.setTheme('system');
    DfFeedback.toast(errors.isEmpty ? 'All local data was reset' : 'Data reset. Session cleanup errors: ${errors.join('; ')}', error: errors.isNotEmpty);
    Get.back();
  }

  @override
  Widget build(BuildContext context) {
    final storageUnit = SettingsStore.to.storageUnit.value;
    return DfPage(
      title: 'Storage & history',
      subtitle: 'All data stays on this device',
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Obx(() {
            final issues = HiveService.to.issues;
            if (issues.isEmpty) return const SizedBox.shrink();
            return Column(children: [
              for (final i in issues)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: DfBanner(
                    'The "${i.box}" store could not be opened: ${i.error}. You can keep it for later recovery or delete only this store.',
                    title: 'Storage recovery',
                    tone: DfTone.error,
                    action: 'Delete this store',
                    onAction: () async {
                      if (await DfFeedback.confirm('Delete "${i.box}"?', 'Only this unreadable store is removed.', confirm: 'Delete', destructive: true)) {
                        await HiveService.to.deleteBox(i.box);
                        _load();
                      }
                    },
                  ),
                ),
            ]);
          }),
          const DfSectionHeader('Usage by module', padding: EdgeInsets.fromLTRB(0, 4, 0, 10)),
          DfListGroup(children: [
            for (final m in Boxes.byModule.keys)
              DfTile(
                title: m,
                subtitle: _usage == null ? 'Calculating…' : Format.bytes(_moduleBytes(m), binary: storageUnit == 'binary'),
                trailing: m == 'App' ? null : IconButton(tooltip: 'Delete $m data', icon: const Icon(Icons.delete_outline_rounded), onPressed: () => _deleteModule(m)),
              ),
          ]),
          const DfSectionHeader('History'),
          DfListGroup(children: [
            for (final e in _historyBoxes.entries)
              DfTile(title: e.key, trailing: TextButton(onPressed: () => _clearHistory(e.key, e.value), child: const Text('Clear'))),
          ]),
          const SizedBox(height: 16),
          const DfBanner('Uninstalling DevFriend normally removes all app-private data. Copies you exported or shared stay wherever you saved them.'),
          const SizedBox(height: 16),
          OutlinedButton.icon(
            style: OutlinedButton.styleFrom(foregroundColor: Theme.of(context).colorScheme.error),
            onPressed: _resetAll,
            icon: const Icon(Icons.warning_amber_rounded),
            label: const Text('Reset all local data'),
          ),
        ],
      ),
    );
  }
}
