import 'package:get/get.dart';

import 'api_lab_routes.dart';
import 'dev_toolkit_routes.dart';
import 'device_lab_routes.dart';
import '../presentation/general/home/quick_actions_view.dart';
import 'location_lab_routes.dart';
import 'network_lab_routes.dart';
import '../presentation/general/sessions/sessions_view.dart';
import '../presentation/general/settings/about_view.dart';
import '../presentation/general/settings/backup_view.dart';
import '../presentation/general/settings/permissions_view.dart';
import '../presentation/general/settings/storage_view.dart';
import '../presentation/general/shell/shell_view.dart';
import '../presentation/general/tools/search_view.dart';
import 'ui_inspector_routes.dart';
import 'app_pages.dart';

/// All pages: app shell + one list per module (each module owns its `<module>_routes.dart`).
List<GetPage<dynamic>> appRoutes() => [
      GetPage(name: PageNames.shell, page: () => const ShellView(), binding: ShellBinding()),
      GetPage(name: PageNames.search, page: () => const SearchView(), binding: SearchBinding(), transition: Transition.fadeIn),
      GetPage(name: PageNames.sessions, page: () => const SessionsView(), binding: SessionsBinding()),
      GetPage(name: PageNames.permissions, page: () => const PermissionsView(), binding: PermissionsBinding()),
      GetPage(name: PageNames.storage, page: () => const StorageView(), binding: StorageBinding()),
      GetPage(name: PageNames.about, page: () => const AboutView()),
      GetPage(name: PageNames.backup, page: () => const BackupView(), binding: BackupBinding()),
      GetPage(name: PageNames.customizeQuick, page: () => const QuickActionsView(), binding: QuickActionsBinding()),
      ...networkLabPages(),
      ...locationLabPages(),
      ...deviceLabPages(),
      ...apiLabPages(),
      ...uiInspectorPages(),
      ...devToolkitPages(),
    ];
