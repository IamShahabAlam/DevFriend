import 'package:flutter/widgets.dart';
import 'package:get/get.dart';

import '../../core/platform/channels/channel_engines.dart';
import '../../core/platform/contracts/device_source.dart';
import '../../core/platform/contracts/inspector_engine.dart';
import '../../core/platform/contracts/location_engine.dart';
import '../../core/platform/contracts/network_engine.dart';
import '../../core/sessions/session_manager.dart';
import '../../core/storage/hive_service.dart';
import '../../core/storage/secure_store.dart';
import '../../core/widgets/df_io.dart';
import '../../features/network_lab/network_lab_routes.dart';
import '../../features/location_lab/location_lab_routes.dart';
import '../../features/device_lab/device_lab_routes.dart';
import '../../features/api_lab/api_lab_routes.dart';
import '../../features/ui_inspector/ui_inspector_routes.dart';
import '../../features/dev_toolkit/dev_toolkit_routes.dart';
import '../backup/backup_service.dart';
import '../navigation.dart';
import '../stores/settings_store.dart';
import '../stores/tool_usage_store.dart';

/// App-wide (permanent) dependencies. Order matters: HiveService must be ready before any store.
/// Tests call this with [secureStore]/[hivePath] and fake engines.
class InitBindings {
  InitBindings({this.secureStore, this.hivePath, this.hiveInMemory = false, this.engines});

  final SecureStore? secureStore;
  final String? hivePath;
  final bool hiveInMemory;
  final PlatformEngines? engines;

  Future<void> dependencies() async {
    WidgetsFlutterBinding.ensureInitialized();
    await Get.putAsync(
      () => HiveService(secureStore: secureStore, path: hivePath, inMemory: hiveInMemory).init(),
      permanent: true,
    );
    Get.put(SettingsStore(), permanent: true);
    Get.put(ToolUsageStore(), permanent: true);
    Get.put(SessionManager(), permanent: true);
    Get.put(SearchService(), permanent: true);
    final backup = Get.put(BackupService(), permanent: true);
    await backup.recoverInterruptedRestore(); // roll back a restore the app died in the middle of

    final e = engines ?? PlatformEngines.forPlatform();
    Get.put<NetworkEngine>(e.network, permanent: true);
    Get.put<LocationEngine>(e.location, permanent: true);
    Get.put<DeviceSource>(e.device, permanent: true);
    Get.put<InspectorEngine>(e.inspector, permanent: true);

    // Module services (session controllers, search providers).
    await registerNetworkLabServices();
    await registerLocationLabServices();
    await registerDeviceLabServices();
    await registerApiLabServices();
    await registerUiInspectorServices();
    await registerDevToolkitServices();

    if (hivePath == null) DfFeedback.cleanTemp(); // next-launch cleanup of temporary share files
  }
}

/// Native engine implementations; Android uses the Kotlin channels, iOS the supported subset.
class PlatformEngines {
  const PlatformEngines({required this.network, required this.location, required this.device, required this.inspector});

  final NetworkEngine network;
  final LocationEngine location;
  final DeviceSource device;
  final InspectorEngine inspector;

  factory PlatformEngines.forPlatform() {
    final android = GetPlatform.isAndroid;
    return PlatformEngines(
      network: android ? ChannelNetworkEngine() : UnsupportedNetworkEngine(),
      location: android ? ChannelLocationEngine() : UnsupportedLocationEngine(),
      device: ChannelDeviceSource(), // implemented natively on Android and iOS
      inspector: android ? ChannelInspectorEngine() : UnsupportedInspectorEngine(),
    );
  }
}
