import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../domain/platform/contracts/device_source.dart';
import '../../app/utils/custom_functions/logger.dart';
import '../../app/config/tokens.dart';
import '../../app/utils/custom_widgets/df_components.dart';
import '../../app/utils/custom_widgets/df_page.dart';
import '../../data/repositories/device_lab/device_lab_repository.dart';
import '../../domain/device_lab/dev_shortcuts.dart';
import '../../domain/device_lab/device_format.dart';
import 'widgets/device_widgets.dart';

/// DEV-S03 controller: readable developer-setting status plus shortcuts. Status is re-read when the user
/// returns from system settings. DevFriend never changes these settings.
class DeveloperSettingsController extends GetxController with WidgetsBindingObserver {
  DeveloperSettingsController({DeviceLabRepository? repository, bool? ios}) : repo = repository ?? DeviceLabRepository(), isIos = ios ?? GetPlatform.isIOS;

  final DeviceLabRepository repo;
  final bool isIos;
  final status = <String, DeviceField>{}.obs;
  final loading = false.obs;
  final error = RxnString();

  List<DevShortcut> get shortcuts => isIos ? DevShortcuts.ios : DevShortcuts.android;

  @override
  void onInit() {
    super.onInit();
    WidgetsBinding.instance.addObserver(this);
    load();
  }

  @override
  void onClose() {
    WidgetsBinding.instance.removeObserver(this);
    super.onClose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) load();
  }

  Future<void> load() async {
    if (loading.value) return;
    loading.value = true;
    error.value = null;
    try {
      final list = await repo.snapshot(const ['developer']);
      status.assignAll({for (final s in list) for (final f in s.fields) f.key: f});
    } on DeviceReadException catch (e) {
      error.value = e.message;
    } catch (e) {
      Logger.logs('Developer status failed: $e', name: 'DeviceLab');
      error.value = 'Developer settings status could not be read.';
    } finally {
      loading.value = false;
    }
  }

  /// Opens the shortcut's settings screen; falls back to instructions when it cannot be opened.
  Future<void> open(BuildContext context, DevShortcut s) async {
    final target = s.target;
    final ok = target != null && await repo.openSettings(target);
    if (ok || !context.mounted) return;
    final canOpenDev = !isIos && s.target == SettingsTarget.wirelessDebugging;
    await InstructionsSheet.show(
      context,
      title: s.title,
      steps: s.steps,
      intro: target == null ? 'This is a manual setting. Follow these steps:' : 'This screen cannot be opened directly on this device. Follow these steps:',
      onOpen: canOpenDev ? () => repo.openSettings(SettingsTarget.developer) : null,
      openLabel: 'Open developer options',
    );
  }
}

class DeveloperSettingsBinding implements Bindings {
  @override
  void dependencies() {
    Get.put(DeveloperSettingsController());
  }
}

class DeveloperSettingsView extends GetView<DeveloperSettingsController> {
  const DeveloperSettingsView({super.key});

  @override
  Widget build(BuildContext context) {
    return DfPage(
      title: 'Developer settings',
      toolId: 'dev.developer',
      actions: [Obx(() => IconButton(tooltip: 'Refresh status', onPressed: controller.loading.value ? null : controller.load, icon: const Icon(Icons.refresh_rounded)))],
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          DfBanner(
            controller.isIos
                ? 'iOS does not let apps read or change developer settings. These are the supported steps.'
                : 'Developer settings require your action. DevFriend can open the right screen or show the steps, but never switches a setting on or off.',
            icon: Icons.shield_outlined,
          ),
          if (!controller.isIos) ...[
            const DfSectionHeader('Current status'),
            Obx(() {
              if (controller.error.value != null && controller.status.isEmpty) {
                return DfBanner(controller.error.value!, tone: DfTone.error, action: 'Try again', onAction: controller.load);
              }
              if (controller.status.isEmpty) {
                return controller.loading.value ? const Center(child: Padding(padding: EdgeInsets.all(16), child: CircularProgressIndicator())) : const SizedBox.shrink();
              }
              return DfListGroup(children: [for (final f in controller.status.values) DeviceFieldTile(f)]);
            }),
          ],
          DfSectionHeader(controller.isIos ? 'iOS developer setup' : 'Shortcuts'),
          Obx(() {
            final st = controller.status;
            return DfListGroup(children: [
              for (final s in controller.shortcuts)
                DfTile(
                  title: s.title,
                  subtitle: s.statusKey != null && st[s.statusKey] != null ? '${s.subtitle}\nStatus: ${_status(st[s.statusKey]!)}' : s.subtitle,
                  leading: const DfIconBadge(Icons.settings_rounded, module: 'DEV'),
                  trailing: IconButton(
                    tooltip: 'Steps for ${s.title}',
                    icon: const Icon(Icons.help_outline_rounded),
                    onPressed: () => InstructionsSheet.show(context, title: s.title, steps: s.steps),
                  ),
                  onTap: () => controller.open(context, s),
                ),
            ]);
          }),
          const SizedBox(height: 12),
          Text(
            controller.isIos
                ? 'Tapping a row shows the steps (iOS only allows opening DevFriend\'s own settings page).'
                : 'Tapping a row opens the matching system screen when Android allows it; otherwise the steps are shown.',
            style: context.tt.bodySmall,
          ),
        ],
      ),
    );
  }

  String _status(DeviceField f) => DeviceFormat.hasValue(f) ? DeviceFormat.value(f) : DeviceFormat.sourceLabel(f.source).toLowerCase();
}
