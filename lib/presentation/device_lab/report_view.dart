import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../app/config/app_info.dart';
import '../../app/service/data_events.dart';
import '../../app/service/service_handler/settings_store.dart';
import '../../domain/platform/contracts/device_source.dart';
import '../../app/utils/custom_functions/logger.dart';
import '../../app/service/getx_service/hive_service.dart';
import '../../app/config/tokens.dart';
import '../../app/utils/custom_functions/format.dart';
import '../../app/utils/custom_widgets/df_components.dart';
import '../../app/utils/custom_widgets/df_io.dart';
import '../../app/utils/custom_widgets/df_page.dart';
import '../../data/repositories/device_lab/device_lab_repository.dart';
import '../../data/services/device_lab/hardware_results.dart';
import '../../data/services/device_lab/public_ip_service.dart';
import '../../data/repositories/device_lab/report_store.dart';
import '../../domain/device_lab/device_format.dart';
import '../../domain/device_lab/device_report.dart';
import '../../domain/device_lab/device_sections.dart';

/// DEV-S05 controller: local report preview. Sensitive values are excluded unless opted in per field;
/// nothing is uploaded; Save is explicit (app-private file + saved_artifacts record).
class ReportController extends GetxController {
  ReportController({DeviceLabRepository? repository, ReportStore? store}) : repo = repository ?? DeviceLabRepository(), store = store ?? ReportStore();

  final DeviceLabRepository repo;
  final ReportStore store;
  final sections = <DeviceSection>[].obs;
  final include = <String>{}.obs;
  final optIn = <String>{}.obs;
  final format = 'text'.obs;
  final loading = false.obs;
  final saving = false.obs;
  final error = RxnString();
  final saved = <SavedReport>[].obs;
  final generatedAt = DateTime.now().toUtc().obs;
  StreamSubscription<Set<String>>? _dataSub;

  @override
  void onInit() {
    super.onInit();
    _dataSub = DataEvents.changes.listen((boxes) {
      if (boxes.contains(Boxes.savedArtifacts)) loadSaved();
    });
    load();
    loadSaved();
  }

  @override
  void onClose() {
    _dataSub?.cancel();
    super.onClose();
  }

  Future<void> load() async {
    if (loading.value) return;
    loading.value = true;
    error.value = null;
    try {
      final list = await repo.snapshot(SectionMeta.ids);
      sections.assignAll(list);
      if (include.isEmpty) include.addAll(list.map((s) => s.id));
      generatedAt.value = DateTime.now().toUtc();
    } on DeviceReadException catch (e) {
      error.value = e.message;
    } catch (e) {
      Logger.logs('Report load failed: $e', name: 'DeviceLab');
      error.value = 'Device information could not be read.';
    } finally {
      loading.value = false;
    }
  }

  Future<void> loadSaved() async {
    try {
      saved.assignAll(await store.list());
    } catch (e) {
      Logger.logs('Saved reports could not be listed: $e', name: 'DeviceLab');
    }
  }

  DeviceField? get publicIp => Get.isRegistered<PublicIpService>() ? PublicIpService.to.result.value : null;

  DeviceReport get report => DeviceReport(
        generatedAt: generatedAt.value,
        platform: GetPlatform.isIOS ? 'iOS' : (GetPlatform.isAndroid ? 'Android' : 'Other'),
        appVersion: '${AppInfo.version} (${AppInfo.build})',
        sections: sections,
        includeSections: include.toSet(),
        sensitiveOptIn: optIn.toSet(),
        binaryBytes: SettingsStore.to.storageUnit.value == 'binary',
        publicIp: publicIp,
        hardware: HardwareResults.to.all,
      );

  String get content => format.value == 'json' ? report.toPrettyJson() : report.toText();

  List<DeviceField> get optInCandidates => ReportPolicy.optInCandidates(sections, publicIp: publicIp);

  void toggleSection(String id, bool on) => on ? include.add(id) : include.remove(id);
  void toggleOptIn(String key, bool on) => on ? optIn.add(key) : optIn.remove(key);

  Future<void> copy() => DfFeedback.copy(content, what: 'Report');

  Future<void> share() async {
    final text = content;
    if (format.value == 'json') {
      await DfFeedback.shareBytes(utf8.encode(text), 'devfriend-device-report.json', mime: 'application/json');
    } else {
      await DfFeedback.shareText(text, subject: 'DevFriend device report');
    }
  }

  Future<void> save() async {
    if (saving.value) return;
    saving.value = true;
    try {
      final r = await store.save(content, format: format.value, generatedAt: generatedAt.value);
      DfFeedback.toast('Saved "${r.name}"');
      await loadSaved();
    } catch (e) {
      Logger.logs('Report save failed: $e', name: 'DeviceLab');
      DfFeedback.toast('The report could not be saved. Check free storage and try again.', error: true);
    } finally {
      saving.value = false;
    }
  }

  Future<void> shareSaved(SavedReport r) async {
    try {
      final text = await store.read(r);
      if (text == null) {
        DfFeedback.toast('The saved file is missing.', error: true);
        return;
      }
      await DfFeedback.shareBytes(utf8.encode(text), r.format == 'json' ? 'devfriend-device-report.json' : 'devfriend-device-report.txt', mime: r.format == 'json' ? 'application/json' : 'text/plain');
    } catch (e) {
      Logger.logs('Share saved report failed: $e', name: 'DeviceLab');
      DfFeedback.toast('The saved report could not be shared.', error: true);
    }
  }

  Future<void> deleteSaved(SavedReport r) async {
    if (!await DfFeedback.confirm('Delete saved report?', '"${r.name}" and its file will be removed from this device.', confirm: 'Delete', destructive: true)) return;
    try {
      await store.delete(r);
      await loadSaved();
    } catch (e) {
      Logger.logs('Delete saved report failed: $e', name: 'DeviceLab');
      DfFeedback.toast('The report could not be deleted.', error: true);
    }
  }
}

class ReportBinding implements Bindings {
  @override
  void dependencies() {
    Get.put(ReportController());
  }
}

class ReportView extends GetView<ReportController> {
  const ReportView({super.key});

  @override
  Widget build(BuildContext context) {
    return DfPage(
      title: 'Diagnostic report',
      toolId: 'dev.report',
      actions: [Obx(() => IconButton(tooltip: 'Regenerate', onPressed: controller.loading.value ? null : controller.load, icon: const Icon(Icons.refresh_rounded)))],
      body: Obx(() {
        if (controller.sections.isEmpty && controller.loading.value) {
          return const Padding(padding: EdgeInsets.symmetric(vertical: 48), child: Center(child: CircularProgressIndicator()));
        }
        if (controller.sections.isEmpty && controller.error.value != null) {
          return DfEmptyState(icon: Icons.error_outline_rounded, title: 'Could not build the report', message: controller.error.value!, action: 'Try again', onAction: controller.load);
        }
        final candidates = controller.optInCandidates;
        final content = controller.content;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            DfCard(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Wrap(spacing: 8, runSpacing: 4, crossAxisAlignment: WrapCrossAlignment.center, children: [
                    Text('Report contents', style: context.tt.titleMedium),
                    const DfStatusChip('Preview', tone: DfTone.info),
                  ]),
                  const SizedBox(height: 4),
                  Text('Generated locally ${Format.dateTime(controller.generatedAt.value)}. Nothing is uploaded.', style: context.tt.bodySmall),
                  const SizedBox(height: 8),
                  for (final s in controller.sections)
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      title: Text(SectionMeta.of(s.id).title),
                      value: controller.include.contains(s.id),
                      onChanged: (v) => controller.toggleSection(s.id, v),
                    ),
                ],
              ),
            ),
            const DfSectionHeader('Sensitive fields'),
            DfBanner(
              candidates.isEmpty
                  ? 'No sensitive values are available on this device. Restricted identifiers stay unavailable.'
                  : 'Sensitive values (addresses, network name, identifiers, public IP) are excluded by default. Turn on only what you want to share.',
              icon: Icons.privacy_tip_outlined,
            ),
            if (candidates.isNotEmpty) ...[
              const SizedBox(height: 8),
              DfListGroup(children: [
                for (final f in candidates)
                  SwitchListTile(
                    key: ValueKey('optin-${f.key}'),
                    title: Text('Include ${f.label}'),
                    subtitle: Text(controller.optIn.contains(f.key) ? DeviceFormat.value(f) : 'Hidden', style: context.tt.bodySmall),
                    value: controller.optIn.contains(f.key),
                    onChanged: (v) => controller.toggleOptIn(f.key, v),
                  ),
              ]),
            ],
            const DfSectionHeader('Format'),
            DfChoiceChips<String>(values: const ['text', 'json'], selected: controller.format.value, label: (v) => v == 'text' ? 'Readable text' : 'JSON', onSelected: (v) => controller.format.value = v),
            const SizedBox(height: 12),
            DfCodeBlock(content, maxLines: null),
            const SizedBox(height: 12),
            DfOutputActions(
              onCopy: controller.copy,
              onShare: controller.share,
              onSave: controller.saving.value ? null : controller.save,
            ),
            const SizedBox(height: 4),
            Text('Save keeps a copy in DevFriend\'s private storage until you delete it.', style: context.tt.bodySmall),
            if (controller.saved.isNotEmpty) ...[
              const DfSectionHeader('Saved reports'),
              DfListGroup(children: [
                for (final r in controller.saved)
                  DfTile(
                    title: r.name,
                    subtitle: '${r.format == 'json' ? 'JSON' : 'Text'} · ${Format.bytes(r.size)}',
                    leading: const DfIconBadge(Icons.description_outlined, module: 'DEV'),
                    trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                      IconButton(tooltip: 'Share ${r.name}', icon: const Icon(Icons.ios_share_rounded), onPressed: () => controller.shareSaved(r)),
                      IconButton(tooltip: 'Delete ${r.name}', icon: const Icon(Icons.delete_outline_rounded), onPressed: () => controller.deleteSaved(r)),
                    ]),
                  ),
              ]),
            ],
          ],
        );
      }),
    );
  }
}
