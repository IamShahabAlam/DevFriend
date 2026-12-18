import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:intl/intl.dart';
import 'package:permission_handler/permission_handler.dart';

import '../../domain/platform/contracts/device_source.dart';
import '../../app/utils/custom_functions/logger.dart';
import '../../app/config/app_theme.dart';
import '../../app/config/tokens.dart';
import '../../app/utils/custom_widgets/df_components.dart';
import '../../app/utils/custom_widgets/df_io.dart';
import '../../app/utils/custom_widgets/df_page.dart';
import '../../data/repositories/device_lab/device_lab_repository.dart';
import '../../domain/device_lab/apps_filter.dart';
import '../../domain/device_lab/dev_shortcuts.dart';
import 'widgets/device_widgets.dart';

/// DevFriend's own runtime permissions shown on DEV-11 (status only; requested at point of use).
class OwnPermission {
  const OwnPermission(this.permission, this.title, this.why, {this.androidOnly = false});
  final Permission permission;
  final String title;
  final String why;
  final bool androidOnly;
}

/// DEV-10/DEV-11 controller: launcher-visible apps (Android) or DevFriend only (iOS), local search, and
/// DevFriend's permission status. No permission is granted or revoked here.
class AppsController extends GetxController with WidgetsBindingObserver {
  AppsController({DeviceLabRepository? repository}) : repo = repository ?? DeviceLabRepository();

  final DeviceLabRepository repo;
  final apps = <InstalledApp>[].obs;
  final query = ''.obs;
  final includeSystem = true.obs;
  final loading = false.obs;
  final error = RxnString();
  final permStatus = <Permission, String>{}.obs;

  static const ownPermissions = [
    OwnPermission(Permission.camera, 'Camera', 'Camera test, QR/barcode scanning, OCR'),
    OwnPermission(Permission.microphone, 'Microphone', 'Microphone test'),
    OwnPermission(Permission.locationWhenInUse, 'Location', 'Location Lab and the Wi-Fi name'),
    OwnPermission(Permission.notification, 'Notifications', 'Running-session notifications with Stop'),
    OwnPermission(Permission.systemAlertWindow, 'Display over other apps', 'Floating UI Inspector', androidOnly: true),
  ];

  List<InstalledApp> get filtered => AppsFilter.apply(apps, query.value, includeSystem: includeSystem.value);

  @override
  void onInit() {
    super.onInit();
    WidgetsBinding.instance.addObserver(this);
    load();
    loadPermissions();
  }

  @override
  void onClose() {
    WidgetsBinding.instance.removeObserver(this);
    super.onClose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) loadPermissions();
  }

  Future<void> load() async {
    if (loading.value) return;
    loading.value = true;
    error.value = null;
    try {
      apps.assignAll(await repo.installedApps());
    } on DeviceReadException catch (e) {
      error.value = e.message;
    } catch (e) {
      Logger.logs('Apps load failed: $e', name: 'DeviceLab');
      error.value = 'The app list could not be read.';
    } finally {
      loading.value = false;
    }
  }

  Future<void> loadPermissions() async {
    for (final p in ownPermissions) {
      if (p.androidOnly && !GetPlatform.isAndroid) continue;
      try {
        permStatus[p.permission] = switch (await p.permission.status) {
          PermissionStatus.granted => 'Allowed',
          PermissionStatus.limited || PermissionStatus.provisional => 'Limited',
          PermissionStatus.permanentlyDenied => 'Blocked',
          PermissionStatus.restricted => 'Restricted',
          PermissionStatus.denied => 'Not allowed',
        };
      } catch (_) {
        permStatus[p.permission] = 'Unknown';
      }
    }
  }

  Future<void> openAppInfo(BuildContext context, {String? packageName}) async {
    final ok = await repo.openSettings(SettingsTarget.appDetails, packageName: packageName);
    if (!ok && context.mounted) {
      await InstructionsSheet.show(context, title: 'App info', steps: DevShortcuts.stepsFor(SettingsTarget.appDetails, ios: GetPlatform.isIOS));
    }
  }
}

class AppsBinding implements Bindings {
  @override
  void dependencies() {
    Get.put(AppsController());
  }
}

class AppsView extends GetView<AppsController> {
  const AppsView({super.key});

  @override
  Widget build(BuildContext context) {
    return DfPage(
      title: 'Apps & permissions',
      toolId: 'dev.apps',
      actions: [Obx(() => IconButton(tooltip: 'Refresh', onPressed: controller.loading.value ? null : controller.load, icon: const Icon(Icons.refresh_rounded)))],
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const DfSectionHeader('DevFriend permissions', padding: EdgeInsets.fromLTRB(0, 4, 0, 10)),
          Obx(() => DfListGroup(children: [
                for (final p in AppsController.ownPermissions)
                  if (!p.androidOnly || GetPlatform.isAndroid)
                    DfTile(
                      title: p.title,
                      subtitle: '${p.why}\nStatus: ${controller.permStatus[p.permission] ?? 'Checking…'}',
                    ),
              ])),
          const SizedBox(height: 8),
          OutlinedButton.icon(
            onPressed: () => controller.openAppInfo(context),
            icon: const Icon(Icons.open_in_new_rounded),
            label: const Text('Open DevFriend app settings'),
          ),
          const SizedBox(height: 4),
          Text('Permissions are requested only when a tool needs them. DevFriend cannot grant or revoke permissions for any app.', style: context.tt.bodySmall),
          DfSectionHeader(GetPlatform.isIOS ? 'This app' : 'Visible apps'),
          if (!GetPlatform.isIOS)
            const DfBanner('Android shows DevFriend only apps with a launcher icon. DevFriend does not request access to all installed packages.'),
          if (GetPlatform.isIOS) const DfBanner('iOS does not let apps list other installed apps. Only DevFriend is shown.'),
          const SizedBox(height: 12),
          TextField(
            decoration: const InputDecoration(prefixIcon: Icon(Icons.search_rounded), hintText: 'Search by name or package'),
            onChanged: (v) => controller.query.value = v,
          ),
          const SizedBox(height: 8),
          Obx(() => SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Include system apps'),
                value: controller.includeSystem.value,
                onChanged: (v) => controller.includeSystem.value = v,
              )),
          Obx(() {
            if (controller.loading.value && controller.apps.isEmpty) {
              return const Padding(padding: EdgeInsets.all(24), child: Center(child: CircularProgressIndicator()));
            }
            if (controller.error.value != null && controller.apps.isEmpty) {
              return DfEmptyState(icon: Icons.error_outline_rounded, title: 'Could not list apps', message: controller.error.value!, action: 'Try again', onAction: controller.load);
            }
            final list = controller.filtered;
            if (list.isEmpty) {
              return DfEmptyState(
                icon: Icons.search_off_rounded,
                title: controller.apps.isEmpty ? 'No visible apps' : 'No matching apps',
                message: controller.apps.isEmpty ? 'The system returned no launcher apps.' : 'Try a different name or package, e.g. "com.android".',
              );
            }
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text('${list.length} of ${controller.apps.length} apps', style: context.tt.bodySmall),
                const SizedBox(height: 8),
                DfListGroup(children: [
                  for (final a in list)
                    DfTile(
                      title: a.label,
                      subtitle: '${a.packageName}${a.versionName == null ? '' : ' · v${a.versionName}'}',
                      leading: CircleAvatar(
                        backgroundColor: context.df.module('DEV').bg,
                        child: Text(a.label.isEmpty ? '?' : a.label.characters.first.toUpperCase(), style: TextStyle(color: context.df.module('DEV').fg, fontWeight: FontWeight.w700)),
                      ),
                      onTap: () => _showApp(context, a),
                    ),
                ]),
              ],
            );
          }),
        ],
      ),
    );
  }

  void _showApp(BuildContext context, InstalledApp a) {
    String date(int? ms) => ms == null || ms <= 0 ? 'Unavailable' : DateFormat.yMMMd().add_Hm().format(DateTime.fromMillisecondsSinceEpoch(ms));
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (c) => DraggableScrollableSheet(
        expand: false,
        initialChildSize: 0.7,
        maxChildSize: 0.95,
        builder: (c, scroll) => ListView(
          controller: scroll,
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
          children: [
            Text(a.label, style: c.tt.titleLarge),
            const SizedBox(height: 4),
            SelectableText(a.packageName, style: AppTheme.mono(c)),
            const SizedBox(height: 12),
            DfKeyValue('Version', a.versionName ?? 'Unavailable'),
            DfKeyValue('Version code', a.versionCode?.toString() ?? 'Unavailable'),
            DfKeyValue('Target SDK', a.targetSdk?.toString() ?? 'Unavailable'),
            DfKeyValue('Minimum SDK', a.minSdk?.toString() ?? 'Unavailable'),
            DfKeyValue('Installed', date(a.firstInstallMs), copyable: false),
            DfKeyValue('Last updated', date(a.lastUpdateMs), copyable: false),
            DfKeyValue('System app', a.isSystem ? 'Yes' : 'No', copyable: false),
            const SizedBox(height: 8),
            Wrap(spacing: 8, runSpacing: 8, children: [
              FilledButton.tonalIcon(
                onPressed: () => controller.openAppInfo(c, packageName: a.packageName),
                icon: const Icon(Icons.open_in_new_rounded),
                label: const Text('Open app info'),
              ),
              OutlinedButton.icon(
                onPressed: () => DfFeedback.copy(a.packageName, what: 'Package name'),
                icon: const Icon(Icons.copy_rounded),
                label: const Text('Copy package'),
              ),
            ]),
            DfSectionHeader('Requested permissions (${a.permissions.length})'),
            if (a.permissions.isEmpty)
              Text('This app requests no permissions, or the system does not expose them.', style: c.tt.bodyMedium)
            else
              DfListGroup(children: [
                for (final p in a.permissions)
                  ListTile(
                    dense: true,
                    title: Text(AppsFilter.shortPermission(p.name)),
                    subtitle: Text(p.name, style: c.tt.bodySmall),
                    trailing: DfStatusChip(p.granted ? 'Granted' : 'Not granted', tone: p.granted ? DfTone.success : DfTone.neutral),
                  ),
              ]),
            const SizedBox(height: 8),
            Text('Grant state as reported by Android for install-time and runtime permissions. Change them in the app info screen.', style: c.tt.bodySmall),
          ],
        ),
      ),
    );
  }
}
