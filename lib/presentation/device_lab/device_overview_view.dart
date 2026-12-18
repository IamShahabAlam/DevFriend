import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:intl/intl.dart';

import '../../routes/navigation.dart';
import '../../routes/app_pages.dart';
import '../../app/service/service_handler/settings_store.dart';
import '../../domain/platform/contracts/device_source.dart';
import '../../app/utils/custom_functions/logger.dart';
import '../../app/config/tokens.dart';
import '../../app/utils/custom_functions/format.dart';
import '../../app/utils/custom_widgets/df_components.dart';
import '../../app/utils/custom_widgets/df_page.dart';
import '../../data/repositories/device_lab/device_lab_repository.dart';
import '../../domain/device_lab/device_format.dart';
import '../../domain/device_lab/device_sections.dart';
import 'widgets/device_widgets.dart';

/// DEV-S01 controller: one snapshot of every section on open/Refresh; memory and battery are re-sampled
/// every 2 s only while the overview is visible (LiveScope).
class DeviceOverviewController extends GetxController {
  DeviceOverviewController({DeviceLabRepository? repository}) : repo = repository ?? DeviceLabRepository();

  final DeviceLabRepository repo;
  final sections = <String, DeviceSection>{}.obs;
  final loading = false.obs;
  final error = RxnString();
  final updatedAt = Rxn<DateTime>();

  static const liveSections = ['memory', 'battery'];

  DeviceSummary get summary => DeviceSummary.from(sections);

  @override
  void onInit() {
    super.onInit();
    load();
  }

  Future<void> load() async {
    if (loading.value) return;
    loading.value = true;
    error.value = null;
    try {
      final list = await repo.snapshot(SectionMeta.ids);
      sections.assignAll({for (final s in list) s.id: s});
      updatedAt.value = DateTime.now();
    } on DeviceReadException catch (e) {
      error.value = e.message;
    } catch (e) {
      Logger.logs('Device overview load failed: $e', name: 'DeviceLab');
      error.value = 'Device information could not be read.';
    } finally {
      loading.value = false;
    }
  }

  Future<void> refreshLive() async {
    if (loading.value || sections.isEmpty) return;
    try {
      final list = await repo.snapshot(liveSections);
      for (final s in list) {
        sections[s.id] = s;
      }
      updatedAt.value = DateTime.now();
    } catch (e) {
      // Live sampling keeps the last values; the explicit Refresh reports errors to the user.
      Logger.logs('Overview live refresh failed: $e', name: 'DeviceLab');
    }
  }
}

class DeviceOverviewBinding implements Bindings {
  @override
  void dependencies() {
    Get.put(DeviceOverviewController());
  }
}

class DeviceOverviewView extends GetView<DeviceOverviewController> {
  const DeviceOverviewView({super.key});

  @override
  Widget build(BuildContext context) {
    return DfPage(
      title: 'Device Lab',
      toolId: 'dev.home',
      actions: [
        Obx(() => IconButton(
              tooltip: 'Refresh',
              onPressed: controller.loading.value ? null : controller.load,
              icon: const Icon(Icons.refresh_rounded),
            )),
      ],
      bottom: DfPrimaryBar(children: [
        FilledButton.icon(
          onPressed: () => AppNav.openToolId('dev.report'),
          icon: const Icon(Icons.summarize_outlined),
          label: const Text('Create diagnostic report'),
        ),
      ]),
      body: LiveScope(
        onTick: controller.refreshLive,
        child: Obx(() {
          final hasData = controller.sections.isNotEmpty;
          if (!hasData && controller.loading.value) {
            return const Padding(
              padding: EdgeInsets.symmetric(vertical: 48),
              child: Column(children: [CircularProgressIndicator(), SizedBox(height: 16), Text('Reading device information…')]),
            );
          }
          if (!hasData && controller.error.value != null) {
            return DfEmptyState(
              icon: Icons.error_outline_rounded,
              title: 'Could not read this device',
              message: controller.error.value!,
              action: 'Try again',
              onAction: controller.load,
            );
          }
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (controller.error.value != null) ...[
                DfBanner(controller.error.value!, tone: DfTone.error, title: 'Refresh failed', action: 'Try again', onAction: controller.load),
                const SizedBox(height: 12),
              ],
              _Hero(summary: controller.summary, updatedAt: controller.updatedAt.value),
              const SizedBox(height: 12),
              _MetricGrid(summary: controller.summary),
              const SizedBox(height: 12),
              Row(children: [
                Expanded(
                  child: FilledButton.tonalIcon(
                    onPressed: () => AppNav.openToolId('dev.developer'),
                    icon: const Icon(Icons.developer_mode_rounded),
                    label: const Text('Developer tools'),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: () => AppNav.openToolId('dev.hardware'),
                    icon: const Icon(Icons.memory_rounded),
                    label: const Text('Hardware tests'),
                  ),
                ),
              ]),
              DfSectionHeader('Device diagnostics', action: 'Refresh', onAction: controller.load),
              DfListGroup(children: [
                for (final s in SectionMeta.all)
                  if (s.id != 'developer')
                    DfTile(
                      title: s.title,
                      subtitle: s.subtitle,
                      leading: DfIconBadge(sectionIcon(s.id), module: 'DEV'),
                      onTap: () => Get.toNamed(PageNames.devDetail, arguments: s.id),
                    ),
                DfTile(
                  title: 'Apps & permissions',
                  subtitle: GetPlatform.isIOS ? 'DevFriend info and permissions' : 'Visible apps, versions & DevFriend permissions',
                  leading: const DfIconBadge(Icons.apps_rounded, module: 'DEV'),
                  onTap: () => AppNav.openToolId('dev.apps'),
                ),
                DfTile(
                  title: 'Developer settings',
                  subtitle: 'Status and shortcuts',
                  leading: const DfIconBadge(Icons.developer_mode_rounded, module: 'DEV'),
                  onTap: () => AppNav.openToolId('dev.developer'),
                ),
                DfTile(
                  title: 'Hardware tests',
                  subtitle: 'Touch, display, camera, mic, speaker, sensors',
                  leading: const DfIconBadge(Icons.fact_check_outlined, module: 'DEV'),
                  onTap: () => AppNav.openToolId('dev.hardware'),
                ),
              ]),
            ],
          );
        }),
      ),
    );
  }
}

class _Hero extends StatelessWidget {
  const _Hero({required this.summary, required this.updatedAt});
  final DeviceSummary summary;
  final DateTime? updatedAt;

  @override
  Widget build(BuildContext context) {
    final fg = context.cs.onPrimary;
    return Container(
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(color: context.cs.primary, borderRadius: BorderRadius.circular(DfTokens.rXLarge)),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(children: [
            Expanded(child: Text('DEVICE SNAPSHOT · LIVE', style: TextStyle(color: fg.withValues(alpha: 0.85), fontSize: 12, letterSpacing: 0.6, fontWeight: FontWeight.w600))),
            Icon(GetPlatform.isIOS ? Icons.phone_iphone_rounded : Icons.phone_android_rounded, color: fg),
          ]),
          const SizedBox(height: 8),
          Semantics(header: true, child: Text(summary.title, style: TextStyle(color: fg, fontSize: 22, fontWeight: FontWeight.w700))),
          const SizedBox(height: 4),
          Text(summary.osLine, style: TextStyle(color: fg.withValues(alpha: 0.9))),
          if (updatedAt != null) ...[
            const SizedBox(height: 8),
            Text('System values · updated ${DateFormat.Hms().format(updatedAt!)}', style: TextStyle(color: fg.withValues(alpha: 0.8), fontSize: 12)),
          ],
        ],
      ),
    );
  }
}

class _MetricGrid extends StatelessWidget {
  const _MetricGrid({required this.summary});
  final DeviceSummary summary;

  @override
  Widget build(BuildContext context) {
    return Obx(() {
      final binary = SettingsStore.to.storageUnit.value == 'binary';
      String bytes(num? v) => v == null ? 'Unavailable' : Format.bytes(v, binary: binary);
      final s = summary;
      final cards = [
        MetricCard(
          icon: Icons.battery_std_rounded,
          label: 'Battery',
          value: s.batteryLevel == null ? 'Unavailable' : '${DeviceFormat.number(s.batteryLevel!)}%',
          caption: s.batteryStatus ?? 'Status unavailable',
          source: s.batteryLevel == null ? 'Unavailable' : 'System · live',
          onTap: () => Get.toNamed(PageNames.devDetail, arguments: 'battery'),
        ),
        MetricCard(
          icon: Icons.storage_rounded,
          label: 'Internal storage (commonly called ROM)',
          value: s.storageAvailable == null ? 'Unavailable' : '${bytes(s.storageAvailable)} free',
          caption: s.storageTotal == null ? 'Size unavailable' : 'of ${bytes(s.storageTotal)} · app data filesystem',
          source: s.storageAvailable == null ? 'Unavailable' : 'System',
          onTap: () => Get.toNamed(PageNames.devDetail, arguments: 'storage'),
        ),
        MetricCard(
          icon: Icons.memory_rounded,
          label: 'RAM',
          value: s.ramAvailable == null ? 'Unavailable' : '${bytes(s.ramAvailable)} available',
          caption: s.ramTotal == null ? 'Total unavailable' : 'of ${bytes(s.ramTotal)} total',
          source: s.ramAvailable == null ? 'Unavailable' : 'System · live',
          onTap: () => Get.toNamed(PageNames.devDetail, arguments: 'memory'),
        ),
        MetricCard(
          icon: Icons.wifi_rounded,
          label: 'Network',
          value: s.transport ?? 'Unavailable',
          caption: switch (s.validated) {
            true => 'Internet validated by OS',
            false => 'Internet not validated',
            null => 'Validation unknown',
          },
          source: s.transport == null ? 'Unavailable' : 'System',
          onTap: () => Get.toNamed(PageNames.devDetail, arguments: 'network'),
        ),
      ];
      return LayoutBuilder(builder: (context, c) {
        final two = c.maxWidth >= 300 && MediaQuery.textScalerOf(context).scale(14) <= 22;
        final w = two ? (c.maxWidth - 12) / 2 : c.maxWidth;
        return Wrap(spacing: 12, runSpacing: 12, children: [for (final card in cards) SizedBox(width: w, child: card)]);
      });
    });
  }
}
