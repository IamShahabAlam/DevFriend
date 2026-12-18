import 'package:flutter/material.dart';
import 'package:get/get.dart';

import 'navigation.dart';
import 'app_pages.dart';
import '../domain/platform/contracts/network_engine.dart';
import '../app/service/getx_service/session_manager.dart';
import '../data/services/network_lab/network_lab_service.dart';
import '../data/services/network_lab/network_session_controller.dart';
import '../presentation/network_lab/views/advanced_view.dart';
import '../presentation/network_lab/views/monitor_view.dart';
import '../presentation/network_lab/views/network_view.dart';
import '../presentation/network_lab/views/profiles_view.dart';
import '../presentation/network_lab/views/scope_view.dart';
import '../presentation/network_lab/views/session_view.dart';
import '../presentation/network_lab/views/speed_test_view.dart';

/// Network Lab pages. Every PageNames route of this module must be registered here.
List<GetPage<dynamic>> networkLabPages() => [
      GetPage(name: PageNames.network, page: () => const NetworkView(), binding: NetworkBinding()),
      GetPage(name: PageNames.netSpeedTest, page: () => const SpeedTestView(), binding: SpeedTestBinding()),
      GetPage(name: PageNames.netProfiles, page: () => const ProfilesView(), binding: ProfilesBinding()),
      GetPage(name: PageNames.netMonitor, page: () => const MonitorView(), binding: MonitorBinding()),
      GetPage(name: PageNames.netScope, page: () => const ScopeView(), binding: ScopeBinding()),
      GetPage(name: PageNames.netAdvanced, page: () => const AdvancedView(), binding: AdvancedBinding()),
      GetPage(name: PageNames.netSession, page: () => const SessionView(), binding: SessionScreenBinding()),
    ];

/// Called once at startup from InitBindings, after the core services and engines are ready.
/// Cheap: no boxes are opened here (they open lazily on first use / first reconcile).
Future<void> registerNetworkLabServices() async {
  final engine = Get.find<NetworkEngine>();
  Get.put(NetworkLabService(engine), permanent: true);
  final session = Get.put(NetworkSessionController(engine), permanent: true);
  SessionManager.to.register(session);
  SearchService.to.register(NetProfileSearchProvider());
}

/// Global search over saved network profiles. Opening a hit shows the profile; it never starts a session.
class NetProfileSearchProvider extends SearchProvider {
  @override
  String get label => 'Network profiles';

  @override
  Future<List<SearchHit>> search(String query, {int limit = 20}) async {
    final q = query.trim().toLowerCase();
    if (q.isEmpty) return const [];
    final svc = NetworkLabService.to;
    await svc.ready();
    return [
      for (final p in svc.profiles.where((p) => p.name.toLowerCase().contains(q)).take(limit))
        SearchHit(
          title: p.name,
          subtitle: 'Network profile · ${p.draft.advancedSummary(svc.baseline.value)}',
          module: 'NET',
          icon: Icons.bookmark_rounded,
          badge: 'Profile',
          onOpen: () => Get.toNamed(PageNames.netProfiles, arguments: {'profileId': p.id}),
        ),
    ];
  }
}
