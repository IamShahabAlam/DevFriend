import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:permission_handler/permission_handler.dart';

import '../../app/service/service_handler/settings_store.dart';
import '../../domain/platform/contracts/device_source.dart';
import '../../app/utils/custom_functions/logger.dart';
import '../../app/config/tokens.dart';
import '../../app/utils/custom_widgets/df_components.dart';
import '../../app/utils/custom_widgets/df_io.dart';
import '../../app/utils/custom_widgets/df_page.dart';
import '../../data/repositories/device_lab/device_lab_repository.dart';
import '../../data/services/device_lab/public_ip_service.dart';
import '../../domain/device_lab/dev_shortcuts.dart';
import '../../domain/device_lab/device_format.dart';
import '../../domain/device_lab/device_sections.dart';
import 'widgets/device_widgets.dart';

/// DEV-S02 controller for one section (route argument = section id).
class DeviceDetailController extends GetxController {
  DeviceDetailController(this.sectionId, {DeviceLabRepository? repository}) : repo = repository ?? DeviceLabRepository();

  final String sectionId;
  final DeviceLabRepository repo;
  final section = Rxn<DeviceSection>();
  final loading = false.obs;
  final error = RxnString();

  SectionMeta get meta => SectionMeta.of(sectionId);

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
      final list = await repo.snapshot([sectionId]);
      section.value = list.isEmpty ? DeviceSection(sectionId, const []) : list.first;
    } on DeviceReadException catch (e) {
      error.value = e.message;
    } catch (e) {
      Logger.logs('Detail $sectionId failed: $e', name: 'DeviceLab');
      error.value = 'This section could not be read.';
    } finally {
      loading.value = false;
    }
  }

  Future<void> refreshLive() async {
    if (loading.value || section.value == null) return;
    try {
      final list = await repo.snapshot([sectionId]);
      if (list.isNotEmpty) section.value = list.first;
    } catch (e) {
      Logger.logs('Detail $sectionId live refresh failed: $e', name: 'DeviceLab');
    }
  }

  Future<void> openSettings(BuildContext context, SettingsTarget target, String title) async {
    final ok = await repo.openSettings(target);
    if (!ok && context.mounted) {
      await InstructionsSheet.show(context, title: title, steps: DevShortcuts.stepsFor(target, ios: GetPlatform.isIOS), intro: 'This screen cannot be opened directly on this device. Follow these steps:');
    }
  }

  /// Asks for location only because the user tapped "Allow location" (needed for the Wi-Fi name).
  Future<void> requestLocation() async {
    try {
      final s = await Permission.locationWhenInUse.request();
      if (s.isPermanentlyDenied) {
        DfFeedback.toast('Location is blocked for DevFriend. Allow it in system settings.');
        await openAppSettings();
      }
    } catch (e) {
      Logger.logs('Location request failed: $e', name: 'DeviceLab');
    }
    await load();
  }
}

/// Section id from the route argument (defaults to `system`).
String detailSectionArg() {
  final arg = Get.arguments;
  return arg is String && arg.isNotEmpty ? arg : 'system';
}

/// Controllers are tagged by section so a closing detail route never hands its controller to the next one.
class DeviceDetailBinding implements Bindings {
  @override
  void dependencies() {
    final id = detailSectionArg();
    Get.put(DeviceDetailController(id), tag: id);
  }
}

class DeviceDetailView extends GetView<DeviceDetailController> {
  DeviceDetailView({super.key}) : sectionId = detailSectionArg();

  final String sectionId;

  @override
  String? get tag => sectionId;

  static const _settingsFor = <String, (SettingsTarget, String)>{
    'system': (SettingsTarget.about, 'Open About phone'),
    'storage': (SettingsTarget.storage, 'Open storage settings'),
    'battery': (SettingsTarget.battery, 'Open battery settings'),
    'network': (SettingsTarget.network, 'Open network settings'),
    'display': (SettingsTarget.display, 'Open display settings'),
    'updates': (SettingsTarget.systemUpdate, 'Open system update settings'),
    'developer': (SettingsTarget.developer, 'Open developer options'),
  };

  @override
  Widget build(BuildContext context) {
    final meta = controller.meta;
    final settings = _settingsFor[meta.id];
    return DfPage(
      title: meta.title,
      subtitle: 'Device Lab · ${meta.live ? 'live, every 2 s' : 'read on demand'}',
      actions: [
        Obx(() => IconButton(tooltip: 'Refresh', onPressed: controller.loading.value ? null : controller.load, icon: const Icon(Icons.refresh_rounded))),
        Obx(() {
          final s = controller.section.value;
          return IconButton(
            tooltip: 'Copy section',
            icon: const Icon(Icons.copy_all_rounded),
            onPressed: s == null ? null : () => DfFeedback.copy(_sectionText(s), what: meta.title),
          );
        }),
      ],
      body: LiveScope(
        enabled: meta.live,
        onTick: controller.refreshLive,
        child: Obx(() {
          final s = controller.section.value;
          final binary = SettingsStore.to.storageUnit.value == 'binary';
          if (s == null && controller.loading.value) {
            return const Padding(padding: EdgeInsets.symmetric(vertical: 48), child: Center(child: CircularProgressIndicator()));
          }
          if (s == null && controller.error.value != null) {
            return DfEmptyState(icon: Icons.error_outline_rounded, title: 'Could not read ${meta.title.toLowerCase()}', message: controller.error.value!, action: 'Try again', onAction: controller.load);
          }
          final fields = s == null ? const <DeviceField>[] : DeviceFormat.withDerived(s);
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (controller.error.value != null) ...[
                DfBanner(controller.error.value!, tone: DfTone.error, action: 'Try again', onAction: controller.load),
                const SizedBox(height: 12),
              ],
              ..._intro(context, meta.id),
              if (meta.id == 'storage') ...[
                Text('Units', style: context.tt.titleSmall),
                const SizedBox(height: 6),
                DfChoiceChips<String>(
                  values: const ['decimal', 'binary'],
                  selected: SettingsStore.to.storageUnit.value,
                  label: (v) => v == 'decimal' ? 'GB (1000³)' : 'GiB (1024³)',
                  onSelected: (v) => SettingsStore.to.storageUnit.save(v),
                ),
                const SizedBox(height: 12),
              ],
              if (fields.isEmpty)
                DfEmptyState(icon: Icons.info_outline_rounded, title: 'Nothing reported', message: GetPlatform.isIOS ? 'iOS does not expose these values to apps.' : 'The system did not report values for this section.')
              else
                DfListGroup(children: [for (final f in fields) DeviceFieldTile(f, binary: binary)]),
              if (meta.id == 'network') ...[const SizedBox(height: 16), _NetworkExtras(fields: fields)],
              if (meta.id == 'display') ...[const SizedBox(height: 16), const _FlutterDisplay()],
              if (settings != null) ...[
                const SizedBox(height: 16),
                OutlinedButton.icon(
                  onPressed: () => controller.openSettings(context, settings.$1, settings.$2.replaceFirst('Open ', '')),
                  icon: const Icon(Icons.open_in_new_rounded),
                  label: Text(settings.$2),
                ),
              ],
            ],
          );
        }),
      ),
    );
  }

  List<Widget> _intro(BuildContext context, String id) {
    final text = switch (id) {
      'storage' => 'Internal storage (commonly called ROM) is flash storage, not read-only memory. Used space is computed only from values of the same filesystem.',
      'memory' => 'Available RAM is the OS estimate of memory apps can use; it is not the same as free RAM. App values are DevFriend only.',
      'battery' => 'Charge level is not battery health. Health is the OS category; no health percentage is inferred.',
      'cpu' => 'System-wide CPU usage is not available to apps, so none is shown.',
      'identifiers' => 'Hardware identifiers are restricted by the OS for ordinary apps. DevFriend uses no privileged access.',
      'updates' => 'Apps cannot check whether an OS update is available. Use the system update settings.',
      _ => null,
    };
    if (text == null) return const [];
    return [DfBanner(text), const SizedBox(height: 12)];
  }

  static String _sectionText(DeviceSection s) {
    final binary = SettingsStore.to.storageUnit.value == 'binary';
    return [
      SectionMeta.of(s.id).title,
      for (final f in DeviceFormat.withDerived(s))
        if (!f.sensitive) '${f.label}: ${DeviceFormat.value(f, binaryBytes: binary)} [${DeviceFormat.sourceLabel(f.source)}]',
    ].join('\n');
  }
}

/// Network extras: location permission for the Wi-Fi name and the opt-in public IP lookup.
class _NetworkExtras extends GetView<DeviceDetailController> {
  const _NetworkExtras({required this.fields});
  final List<DeviceField> fields;

  @override
  String? get tag => 'network';

  @override
  Widget build(BuildContext context) {
    final ssid = fields.where((f) => f.key == DeviceKeys.ssid).firstOrNull;
    final needsLocation = GetPlatform.isAndroid && ssid != null && ssid.source == FieldSource.restricted && (ssid.note ?? '').contains('location permission');
    final ip = PublicIpService.to;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (needsLocation) ...[
          DfBanner(
            'Android shows the Wi-Fi name only to apps allowed to use location. DevFriend uses it only to display the name here.',
            title: 'Wi-Fi name hidden',
            tone: DfTone.warning,
            action: 'Allow location',
            onAction: controller.requestLocation,
          ),
          const SizedBox(height: 16),
        ],
        DfCard(
          child: Obx(() {
            final r = ip.result.value;
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Public IP (optional)', style: context.tt.titleSmall),
                const SizedBox(height: 6),
                Text(
                  'Looking it up sends one HTTPS request to ${ip.endpoint}. That service sees your public IP address; nothing else is sent. '
                  'The result stays on this screen for this session and is excluded from reports unless you opt in.',
                  style: context.tt.bodySmall,
                ),
                const SizedBox(height: 8),
                if (r != null) DeviceFieldTile(r),
                if (ip.error.value != null) ...[DfBanner(ip.error.value!, tone: DfTone.error), const SizedBox(height: 8)],
                Wrap(spacing: 8, runSpacing: 8, children: [
                  FilledButton.tonalIcon(
                    onPressed: ip.busy.value
                        ? null
                        : () async {
                            try {
                              await ip.lookup();
                            } catch (_) {
                              // message shown from ip.error
                            }
                          },
                    icon: ip.busy.value ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2)) : const Icon(Icons.public_rounded),
                    label: Text(r == null ? 'Look up public IP' : 'Look up again'),
                  ),
                  if (r != null) TextButton(onPressed: ip.clear, child: const Text('Forget')),
                ]),
              ],
            );
          }),
        ),
      ],
    );
  }
}

/// UI diagnostics as Flutter sees them (logical size, pixel ratio, text scale, insets).
class _FlutterDisplay extends StatelessWidget {
  const _FlutterDisplay();

  @override
  Widget build(BuildContext context) {
    final mq = MediaQuery.of(context);
    String n(double v) => DeviceFormat.number(v, decimals: 2);
    final fields = [
      DeviceField(key: 'ui.logicalSize', label: 'App window (logical)', value: '${n(mq.size.width)} × ${n(mq.size.height)}', unit: 'dp', source: FieldSource.application),
      DeviceField(key: 'ui.pixelRatio', label: 'Device pixel ratio', value: mq.devicePixelRatio, unit: '×', source: FieldSource.application),
      DeviceField(key: 'ui.textScale', label: 'Text scale applied', value: double.parse(mq.textScaler.scale(1).toStringAsFixed(3)), unit: '×', source: FieldSource.application),
      DeviceField(key: 'ui.padding', label: 'Safe-area insets (top / bottom)', value: '${n(mq.padding.top)} / ${n(mq.padding.bottom)}', unit: 'dp', source: FieldSource.application),
      DeviceField(key: 'ui.brightness', label: 'Platform brightness', value: mq.platformBrightness == Brightness.dark ? 'Dark' : 'Light', source: FieldSource.application),
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const DfSectionHeader('As seen by this app', padding: EdgeInsets.fromLTRB(0, 4, 0, 10)),
        DfListGroup(children: [for (final f in fields) DeviceFieldTile(f)]),
      ],
    );
  }
}
