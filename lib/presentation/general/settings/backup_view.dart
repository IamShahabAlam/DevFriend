import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../../data/repositories/backup/backup_codec.dart';
import '../../../data/services/backup/backup_service.dart';
import '../../../app/utils/custom_functions/logger.dart';
import '../../../app/service/getx_service/hive_service.dart';
import '../../../app/config/tokens.dart';
import '../../../app/utils/custom_functions/format.dart';
import '../../../app/utils/custom_widgets/df_components.dart';
import '../../../app/utils/custom_widgets/df_io.dart';
import '../../../app/utils/custom_widgets/df_page.dart';

enum RestorePhase { idle, reading, preview, applying, done, error }

/// APP-06 Local backup & restore (`.devfriend.zip`, spec §4.3).
class BackupController extends GetxController {
  static const maxBackupBytes = 50 * 1000 * 1000;

  // Export
  final selected = <String>{}.obs;
  final includeFiles = false.obs;
  final exporting = false.obs;
  final counts = <String, int>{}.obs; // scope id → items currently stored
  final exportError = RxnString();

  // Restore
  final phase = RestorePhase.idle.obs;
  final restoreError = RxnString();
  final fileLabel = ''.obs;
  BackupContents? contents;
  final restoreScopes = <String>{}.obs;
  final previews = <BoxPreview>[].obs;
  final policy = ConflictPolicy.keepBoth.obs;
  ImportSummary? summary;

  @override
  void onInit() {
    super.onInit();
    selected.addAll(BackupScope.all.where((s) => s.selectedByDefault).map((s) => s.id));
    loadCounts();
  }

  Future<void> loadCounts() async {
    final out = <String, int>{};
    for (final s in BackupScope.all) {
      var n = 0;
      for (final b in s.boxes) {
        try {
          n += (await HiveService.to.box(b)).length;
        } catch (_) {
          // Unreadable box: reported by Storage; counted as 0 here.
        }
      }
      out[s.id] = n;
    }
    counts.assignAll(out);
  }

  bool get sensitiveSelected => BackupScope.all.any((s) => s.sensitive && selected.contains(s.id)) || includeFiles.value;

  void toggleScope(String id, bool on) => on ? selected.add(id) : selected.remove(id);

  Future<void> export({required bool save}) async {
    if (selected.isEmpty) return;
    if (sensitiveSelected &&
        !await DfFeedback.confirm(
          'Include sensitive data?',
          'This backup will contain location data, history, drafts or saved files. Anyone with the file can read them. Share it only with people and places you trust.',
          confirm: 'Continue',
        )) {
      return;
    }
    exporting.value = true;
    exportError.value = null;
    try {
      final now = DateTime.now().toUtc();
      final result = await BackupService.to.export(selected.toSet(), includeFiles: includeFiles.value, now: now);
      final name = BackupService.fileName(now);
      if (save) {
        final path = await FilePicker.platform.saveFile(dialogTitle: 'Save backup', fileName: name, bytes: result.bytes);
        if (path != null) DfFeedback.toast('Backup saved (${Format.bytes(result.bytes.length)})');
      } else {
        await DfFeedback.shareBytes(result.bytes, name, mime: 'application/zip');
      }
      if (result.skippedFileRecords > 0) {
        DfFeedback.toast('${result.skippedFileRecords} item(s) with saved files were left out. Turn on "Include saved files" to add them.');
      }
    } catch (e) {
      Logger.logs('Backup export failed: $e');
      exportError.value = 'The backup could not be created: $e';
    } finally {
      exporting.value = false;
    }
  }

  Future<void> pickBackup() async {
    restoreError.value = null;
    try {
      final picked = await FilePicker.platform.pickFiles(dialogTitle: 'Choose a DevFriend backup', type: FileType.any, withData: false);
      final file = picked?.files.single;
      if (file == null) return;
      if (file.size > maxBackupBytes) {
        _fail('This file is ${Format.bytes(file.size)}. Backups larger than ${Format.bytes(maxBackupBytes)} are not accepted.');
        return;
      }
      final Uint8List bytes;
      if (file.bytes != null) {
        bytes = file.bytes!;
      } else if (file.path != null) {
        bytes = await File(file.path!).readAsBytes();
      } else {
        _fail('The selected file could not be read.');
        return;
      }
      await loadBackup(bytes, file.name);
    } catch (e) {
      Logger.logs('Backup pick failed: $e');
      _fail('The selected file could not be opened: $e');
    }
  }

  /// Validates [bytes] off the UI isolate and prepares the preview.
  Future<void> loadBackup(Uint8List bytes, String label) async {
    phase.value = RestorePhase.reading;
    fileLabel.value = label;
    try {
      final c = await Isolate.run(() => BackupCodec.decode(bytes));
      contents = c;
      restoreScopes.assignAll(BackupScope.all.where((s) => s.boxes.any(c.boxes.containsKey)).map((s) => s.id));
      await refreshPreview();
      phase.value = RestorePhase.preview;
    } on BackupException catch (e) {
      _fail(e.message);
    } catch (e) {
      Logger.logs('Backup read failed: $e');
      _fail('This file could not be read as a DevFriend backup.');
    }
  }

  Set<String> get _selectedBoxes => {
        for (final s in BackupScope.all)
          if (restoreScopes.contains(s.id)) ...s.boxes,
      };

  Future<void> refreshPreview() async {
    final c = contents;
    if (c == null) return;
    final keys = await BackupService.to.existingKeys(c.boxes.keys);
    previews.assignAll(BackupPlanner.preview(c, _selectedBoxes, keys));
  }

  void toggleRestoreScope(String id, bool on) {
    on ? restoreScopes.add(id) : restoreScopes.remove(id);
    refreshPreview();
  }

  int get conflicts => previews.fold(0, (n, p) => n + p.conflicts);
  int get incoming => previews.fold(0, (n, p) => n + p.incoming);

  Future<void> restore() async {
    final c = contents;
    if (c == null || restoreScopes.isEmpty) return;
    final verb = switch (policy.value) {
      ConflictPolicy.keepBoth => 'Items that already exist are kept and the imported ones added as copies.',
      ConflictPolicy.replace => 'Items that already exist will be replaced by the backup version.',
      ConflictPolicy.skip => 'Items that already exist are left unchanged.',
    };
    if (!await DfFeedback.confirm('Restore $incoming item(s)?', '$verb Data not in the backup is never deleted.', confirm: 'Restore')) return;
    phase.value = RestorePhase.applying;
    try {
      final staged = await BackupService.to.stage(c, _selectedBoxes, policy.value);
      summary = await BackupService.to.commit(staged);
      phase.value = RestorePhase.done;
      loadCounts();
    } on BackupException catch (e) {
      _fail(e.message);
    } catch (e) {
      Logger.logs('Restore failed: $e');
      _fail('The restore failed: $e');
    }
  }

  void resetRestore() {
    contents = null;
    summary = null;
    previews.clear();
    restoreScopes.clear();
    restoreError.value = null;
    phase.value = RestorePhase.idle;
  }

  void _fail(String message) {
    restoreError.value = message;
    phase.value = RestorePhase.error;
  }
}

class BackupBinding extends Bindings {
  @override
  void dependencies() {
    Get.lazyPut(BackupController.new);
  }
}

class BackupView extends GetView<BackupController> {
  const BackupView({super.key});

  @override
  Widget build(BuildContext context) {
    return DfPage(
      title: 'Backup & restore',
      subtitle: 'A .devfriend.zip file you keep',
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const DfBanner(
            'Backups are created on this device and go only where you save or share them. Secret values, cookies and encryption keys are never included.',
            icon: Icons.shield_outlined,
          ),
          const DfSectionHeader('Create a backup'),
          _ExportCard(controller: controller),
          const DfSectionHeader('Restore from a backup'),
          _RestoreCard(controller: controller),
        ],
      ),
    );
  }
}

class _ExportCard extends StatelessWidget {
  const _ExportCard({required this.controller});
  final BackupController controller;

  @override
  Widget build(BuildContext context) {
    return Obx(() {
      final c = controller;
      return DfCard(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (final s in BackupScope.all)
              CheckboxListTile(
                value: c.selected.contains(s.id),
                onChanged: (v) => c.toggleScope(s.id, v ?? false),
                title: Text(s.label),
                subtitle: Text('${s.description}\n${c.counts[s.id] ?? 0} item(s)${s.sensitive ? ' · sensitive' : ''}'),
                isThreeLine: true,
                controlAffinity: ListTileControlAffinity.leading,
              ),
            SwitchListTile(
              value: c.includeFiles.value,
              onChanged: (v) => c.includeFiles.value = v,
              title: const Text('Include saved files'),
              subtitle: const Text('Saved reports, screenshots and response files referenced by the selected items'),
            ),
            const Divider(height: 1),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text('Never included', style: context.tt.labelLarge),
                  const SizedBox(height: 4),
                  for (final e in alwaysExcluded) Text('• $e', style: context.tt.bodySmall?.copyWith(color: context.df.textMuted)),
                  if (c.sensitiveSelected) ...[
                    const SizedBox(height: 12),
                    const DfBanner('The selection contains sensitive data. You will be asked to confirm.', tone: DfTone.warning),
                  ],
                  if (c.exportError.value != null) ...[
                    const SizedBox(height: 12),
                    DfBanner(c.exportError.value!, tone: DfTone.error),
                  ],
                  const SizedBox(height: 12),
                  Wrap(
                    spacing: 12,
                    runSpacing: 8,
                    children: [
                      FilledButton.icon(
                        onPressed: c.exporting.value || c.selected.isEmpty ? null : () => c.export(save: true),
                        icon: c.exporting.value
                            ? const SizedBox.square(dimension: 18, child: CircularProgressIndicator(strokeWidth: 2))
                            : const Icon(Icons.save_alt_rounded),
                        label: const Text('Save backup'),
                      ),
                      OutlinedButton.icon(
                        onPressed: c.exporting.value || c.selected.isEmpty ? null : () => c.export(save: false),
                        icon: const Icon(Icons.ios_share_rounded),
                        label: const Text('Share'),
                      ),
                    ],
                  ),
                  if (c.selected.isEmpty)
                    Padding(padding: const EdgeInsets.only(top: 8), child: Text('Select at least one item to back up.', style: context.tt.bodySmall)),
                ],
              ),
            ),
          ],
        ),
      );
    });
  }
}

class _RestoreCard extends StatelessWidget {
  const _RestoreCard({required this.controller});
  final BackupController controller;

  @override
  Widget build(BuildContext context) {
    return Obx(() {
      final c = controller;
      return switch (c.phase.value) {
        RestorePhase.idle => DfCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text('Choose a .devfriend.zip file. You will see what it contains and choose how to handle items that already exist before anything changes.',
                    style: context.tt.bodyMedium),
                const SizedBox(height: 12),
                Align(
                  alignment: Alignment.centerLeft,
                  child: FilledButton.tonalIcon(onPressed: c.pickBackup, icon: const Icon(Icons.folder_open_rounded), label: const Text('Choose backup file')),
                ),
              ],
            ),
          ),
        RestorePhase.reading => _progress(context, 'Checking ${c.fileLabel.value}…'),
        RestorePhase.applying => _progress(context, 'Restoring…'),
        RestorePhase.error => DfCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                DfBanner(c.restoreError.value ?? 'Unknown error', title: 'Backup not restored', tone: DfTone.error),
                const SizedBox(height: 12),
                Align(alignment: Alignment.centerLeft, child: OutlinedButton(onPressed: c.resetRestore, child: const Text('Choose another file'))),
              ],
            ),
          ),
        RestorePhase.done => DfCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                DfBanner('${c.summary}${(c.summary?.files ?? 0) > 0 ? ', ${c.summary!.files} file(s)' : ''}.', title: 'Restore complete', tone: DfTone.success),
                const SizedBox(height: 12),
                Align(alignment: Alignment.centerLeft, child: OutlinedButton(onPressed: c.resetRestore, child: const Text('Done'))),
              ],
            ),
          ),
        RestorePhase.preview => _preview(context, c),
      };
    });
  }

  Widget _progress(BuildContext context, String label) => DfCard(
        child: Row(children: [
          const SizedBox.square(dimension: 20, child: CircularProgressIndicator(strokeWidth: 2)),
          const SizedBox(width: 12),
          Expanded(child: Text(label)),
        ]),
      );

  Widget _preview(BuildContext context, BackupController c) {
    final b = c.contents!;
    final available = BackupScope.all.where((s) => s.boxes.any(b.boxes.containsKey)).toList();
    return DfCard(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(c.fileLabel.value, style: context.tt.titleSmall),
                Text('Created ${Format.dateTime(b.createdAt)} · DevFriend ${b.appVersion} · checksums verified', style: context.tt.bodySmall),
              ],
            ),
          ),
          for (final s in available)
            CheckboxListTile(
              value: c.restoreScopes.contains(s.id),
              onChanged: (v) => c.toggleRestoreScope(s.id, v ?? false),
              title: Text(s.label),
              subtitle: Text(_scopeLine(c, s)),
              controlAffinity: ListTileControlAffinity.leading,
            ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text('${c.incoming} item(s) selected · ${c.conflicts} already on this device', style: context.tt.labelLarge),
                const SizedBox(height: 8),
                Text('When an item already exists', style: context.tt.bodySmall),
                const SizedBox(height: 4),
                DfChoiceChips<ConflictPolicy>(
                  values: ConflictPolicy.values,
                  selected: c.policy.value,
                  label: (p) => switch (p) {
                    ConflictPolicy.keepBoth => 'Keep both',
                    ConflictPolicy.replace => 'Replace',
                    ConflictPolicy.skip => 'Skip',
                  },
                  onSelected: (p) => c.policy.value = p,
                ),
                const SizedBox(height: 4),
                Text(
                  switch (c.policy.value) {
                    ConflictPolicy.keepBoth => 'Imported items get new IDs and an "(imported)" label; settings keep your current values.',
                    ConflictPolicy.replace => 'Existing items and settings are overwritten by the backup version.',
                    ConflictPolicy.skip => 'Only new items are added.',
                  },
                  style: context.tt.bodySmall?.copyWith(color: context.df.textMuted),
                ),
                const SizedBox(height: 12),
                Wrap(spacing: 12, runSpacing: 8, children: [
                  FilledButton.icon(
                    onPressed: c.restoreScopes.isEmpty ? null : c.restore,
                    icon: const Icon(Icons.restore_rounded),
                    label: const Text('Restore'),
                  ),
                  TextButton(onPressed: c.resetRestore, child: const Text('Cancel')),
                ]),
              ],
            ),
          ),
        ],
      ),
    );
  }

  String _scopeLine(BackupController c, BackupScope s) {
    var incoming = 0;
    var conflicts = 0;
    for (final p in c.previews.where((p) => s.boxes.contains(p.box))) {
      incoming += p.incoming;
      conflicts += p.conflicts;
    }
    if (!c.restoreScopes.contains(s.id)) {
      final n = s.boxes.fold<int>(0, (sum, box) => sum + (c.contents?.count(box) ?? 0));
      return '$n item(s) · not selected';
    }
    return '$incoming item(s) · ${incoming - conflicts} new · $conflicts existing';
  }
}
