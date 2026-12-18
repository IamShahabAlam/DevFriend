import 'package:get/get.dart';

import '../../routes/app_pages.dart';
import '../../domain/platform/capability.dart';
import '../../app/utils/custom_widgets/df_io.dart';
import '../../data/services/location_lab/actual_location.dart';
import '../../data/services/location_lab/location_session.dart';

enum StartGate { ready, setup, notSupported, permissionDenied }

/// Checks prerequisites immediately before a user-initiated Start (spec §5: Checking prerequisites →
/// Permission/setup → Starting). Never starts anything by itself.
Future<StartGate> checkMockPrerequisites({bool navigate = true}) async {
  final svc = LocationSessionService.to;
  var cap = await svc.refreshCapability();
  if (cap.status == CapabilityStatus.notSupported) {
    DfFeedback.toast(cap.reason ?? 'Mock location is not supported here.', error: true);
    return StartGate.notSupported;
  }
  if (cap.status == CapabilityStatus.setupRequired && cap.action == LocActions.grantLocation) {
    final src = Get.find<ActualLocationSource>();
    final st = await src.request();
    if (st == ActualLocStatus.denied || st == ActualLocStatus.deniedForever || st == ActualLocStatus.error) {
      DfFeedback.toast('Location permission is needed to run the mock-location service. ${st == ActualLocStatus.deniedForever ? 'Allow it in app settings.' : ''}', error: true);
      return StartGate.permissionDenied;
    }
    cap = await svc.refreshCapability();
  }
  if (cap.status == CapabilityStatus.setupRequired) {
    if (navigate) Get.toNamed(PageNames.locSetup);
    return StartGate.setup;
  }
  // Optional: notification permission so the persistent notification with Stop is visible.
  await Get.find<ActualLocationSource>().requestNotifications();
  return StartGate.ready;
}
