import 'package:get/get.dart';

import '../../features/api_lab/api_lab_routes.dart';
import '../../features/dev_toolkit/dev_toolkit_routes.dart';
import '../../features/device_lab/device_lab_routes.dart';
import '../../features/home/quick_actions_view.dart';
import '../../features/location_lab/location_lab_routes.dart';
import '../../features/network_lab/network_lab_routes.dart';
import '../../features/sessions/sessions_view.dart';
import '../../features/settings/about_view.dart';
import '../../features/settings/backup_view.dart';
import '../../features/settings/permissions_view.dart';
import '../../features/settings/storage_view.dart';
import '../../features/shell/shell_view.dart';
import '../../features/tools/search_view.dart';
import '../../features/ui_inspector/ui_inspector_routes.dart';
import 'app_pages.dart';

/// All pages: app shell + one list per module (each module owns its `<module>_routes.dart`).
List<GetPage<dynamic>> appRoutes() => [
      GetPage(name: PageNames.shell, page: () => const ShellView(), binding: ShellBinding()),
      GetPage(name: PageNames.search, page: () => const SearchView(), binding: SearchBinding(), transition: Transition.fadeIn),
      GetPage(name: PageNames.sessions, page: () => const SessionsView()),
      GetPage(name: PageNames.permissions, page: () => const PermissionsView()),
      GetPage(name: PageNames.storage, page: () => const StorageView()),
      GetPage(name: PageNames.about, page: () => const AboutView()),
      GetPage(name: PageNames.backup, page: () => const BackupView(), binding: BackupBinding()),
      GetPage(name: PageNames.customizeQuick, page: () => const QuickActionsView()),
      ...networkLabPages(),
      ...locationLabPages(),
      ...deviceLabPages(),
      ...apiLabPages(),
      ...uiInspectorPages(),
      ...devToolkitPages(),
    ];
