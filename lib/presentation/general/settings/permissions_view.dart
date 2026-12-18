import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:permission_handler/permission_handler.dart';

import '../../../app/utils/custom_widgets/df_components.dart';
import '../../../app/utils/custom_widgets/df_page.dart';

class _PermInfo {
  const _PermInfo(this.permission, this.title, this.why, this.icon, {this.androidOnly = false});
  final Permission permission;
  final String title;
  final String why;
  final IconData icon;
  final bool androidOnly;
}

/// Reads DevFriend's own permission status, and reads it again when the app resumes (the user may
/// have changed it in system settings).
class PermissionsController extends GetxController with WidgetsBindingObserver {
  static const perms = [
    _PermInfo(Permission.locationWhenInUse, 'Location', 'Show your actual position and record real routes in Location Lab.', Icons.location_on_outlined),
    _PermInfo(Permission.camera, 'Camera', 'QR/barcode scanning, OCR capture and the camera hardware test.', Icons.photo_camera_outlined),
    _PermInfo(Permission.microphone, 'Microphone', 'Microphone hardware test (recording is discarded by default).', Icons.mic_none_rounded),
    _PermInfo(Permission.notification, 'Notifications', 'Show running simulations with a Stop action.', Icons.notifications_none_rounded),
    _PermInfo(Permission.systemAlertWindow, 'Display over other apps', 'Floating UI Inspector toolbox (Android).', Icons.picture_in_picture_alt_outlined, androidOnly: true),
  ];

  final status = <Permission, PermissionStatus>{}.obs;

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
    if (state == AppLifecycleState.resumed) load(); // user may have changed it in system settings
  }

  Future<void> load() async {
    final read = <Permission, PermissionStatus>{};
    for (final p in perms) {
      if (p.androidOnly && !GetPlatform.isAndroid) continue;
      try {
        read[p.permission] = await p.permission.status;
      } catch (_) {}
    }
    if (!isClosed) status.addAll(read);
  }
}

class PermissionsBinding implements Bindings {
  @override
  void dependencies() {
    Get.put(PermissionsController());
  }
}

/// Permission center: shows DevFriend's own permission status. Nothing is requested here; tools
/// ask at the point of use (spec §3.4). "Open settings" lets the user change a decision.
class PermissionsView extends GetView<PermissionsController> {
  const PermissionsView({super.key});

  (String, DfTone) _label(PermissionStatus? s) => switch (s) {
        PermissionStatus.granted => ('Allowed', DfTone.success),
        PermissionStatus.limited || PermissionStatus.provisional => ('Limited', DfTone.warning),
        PermissionStatus.permanentlyDenied => ('Blocked', DfTone.error),
        PermissionStatus.restricted => ('Restricted', DfTone.warning),
        PermissionStatus.denied => ('Not allowed', DfTone.neutral),
        null => ('Unknown', DfTone.neutral),
      };

  Widget _chip(PermissionStatus? s) {
    final (l, t) = _label(s);
    return DfStatusChip(l, tone: t);
  }

  @override
  Widget build(BuildContext context) {
    return DfPage(
      title: 'Permission center',
      subtitle: 'Requested only when you use a tool',
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Obx(() => DfListGroup(children: [
                for (final p in PermissionsController.perms)
                  if (!p.androidOnly || GetPlatform.isAndroid)
                    DfTile(
                      title: p.title,
                      subtitle: p.why,
                      leading: Icon(p.icon),
                      trailing: _chip(controller.status[p.permission]),
                    ),
              ])),
          const SizedBox(height: 12),
          const DfBanner(
            'VPN (Network Lab) and mock-location (Location Lab) access are granted through system dialogs and Developer Options when you start those tools; their status is shown inside each module.',
          ),
          const SizedBox(height: 16),
          FilledButton.tonalIcon(onPressed: openAppSettings, icon: const Icon(Icons.open_in_new_rounded), label: const Text('Open system app settings')),
        ],
      ),
    );
  }
}
