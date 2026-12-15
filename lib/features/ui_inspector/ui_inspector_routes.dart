import 'package:get/get.dart';

import '../../app/routes/app_pages.dart';
import '../../core/platform/contracts/inspector_engine.dart';
import '../../core/sessions/session_manager.dart';
import 'data/ui_store.dart';
import 'inspector_session.dart';
import 'views/annotate_view.dart';
import 'views/colors_view.dart';
import 'views/compare_view.dart';
import 'views/contrast_view.dart';
import 'views/inspector_home_view.dart';
import 'views/workspace_view.dart';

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
