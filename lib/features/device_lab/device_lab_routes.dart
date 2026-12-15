import 'package:get/get.dart';

import '../../app/routes/app_pages.dart';
import 'apps_view.dart';
import 'data/hardware_results.dart';
import 'data/public_ip_service.dart';
import 'developer_settings_view.dart';
import 'device_detail_view.dart';
import 'device_overview_view.dart';
import 'hardware/hardware_hub_view.dart';
import 'report_view.dart';

/// Device Lab pages. Every PageNames route of this module must be registered here.
/// Individual hardware tests are pushed from the hub with `Get.to(..., routeName: '/dev/hardware/<id>')`.
List<GetPage<dynamic>> deviceLabPages() => [
      GetPage(name: PageNames.device, page: () => const DeviceOverviewView(), binding: DeviceOverviewBinding()),
      GetPage(name: PageNames.devDetail, page: () => DeviceDetailView(), binding: DeviceDetailBinding()),
      GetPage(name: PageNames.devDeveloper, page: () => const DeveloperSettingsView(), binding: DeveloperSettingsBinding()),
      GetPage(name: PageNames.devHardware, page: () => const HardwareHubView(), binding: HardwareHubBinding()),
      GetPage(name: PageNames.devApps, page: () => const AppsView(), binding: AppsBinding()),
      GetPage(name: PageNames.devReport, page: () => const ReportView(), binding: ReportBinding()),
    ];

/// Called once at startup from InitBindings. Only cheap in-memory services: manual hardware results and
/// the (opt-in, never automatic) public IP lookup result of this session.
Future<void> registerDeviceLabServices() async {
  Get.put(HardwareResults(), permanent: true);
  Get.put(PublicIpService(), permanent: true);
}
