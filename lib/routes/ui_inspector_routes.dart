import 'package:get/get.dart';

import 'app_pages.dart';
import '../domain/platform/contracts/inspector_engine.dart';
import '../app/service/getx_service/session_manager.dart';
import '../data/repositories/ui_inspector/ui_store.dart';
import '../data/services/ui_inspector/inspector_session.dart';
import '../presentation/ui_inspector/views/annotate_view.dart';
import '../presentation/ui_inspector/views/colors_view.dart';
import '../presentation/ui_inspector/views/compare_view.dart';
import '../presentation/ui_inspector/views/contrast_view.dart';
import '../presentation/ui_inspector/views/inspector_home_view.dart';
import '../presentation/ui_inspector/views/workspace_view.dart';

/// UI Inspector pages. Every PageNames route of this module must be registered here.
List<GetPage<dynamic>> uiInspectorPages() => [
      GetPage(name: PageNames.inspector, page: () => const InspectorHomeView(), binding: InspectorHomeBinding()),
      GetPage(name: PageNames.uiWorkspace, page: () => const WorkspaceView(), binding: WorkspaceBinding()),
      GetPage(name: PageNames.uiContrast, page: () => const ContrastView(), binding: ContrastBinding()),
      GetPage(name: PageNames.uiCompare, page: () => const CompareView(), binding: CompareBinding()),
      GetPage(name: PageNames.uiAnnotate, page: () => const AnnotateView(), binding: AnnotateBinding()),
      GetPage(name: PageNames.uiColors, page: () => const ColorsView(), binding: ColorsBinding()),
    ];

/// Called once at startup from InitBindings. Boxes open lazily (first use), the session controller
/// mirrors the native overlay so Active Sessions / Stop All can remove it.
Future<void> registerUiInspectorServices() async {
  Get.put(UiInspectorStore(), permanent: true);
  final session = Get.put(InspectorSessionController(Get.find<InspectorEngine>()), permanent: true);
  SessionManager.to.register(session);
}
