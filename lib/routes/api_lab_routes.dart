import 'package:get/get.dart';

import 'navigation.dart';
import 'app_pages.dart';
import '../presentation/api_lab/api_home_view.dart';
import '../presentation/api_lab/api_search_view.dart';
import '../presentation/api_lab/collection_view.dart';
import '../data/repositories/api_lab/api_history.dart';
import '../presentation/api_lab/api_search_provider.dart';
import '../data/repositories/api_lab/api_workspace.dart';
import '../presentation/api_lab/environments_view.dart';
import '../presentation/api_lab/history_view.dart';
import '../presentation/api_lab/import_view.dart';
import '../presentation/api_lab/postman_view.dart';
import '../presentation/api_lab/request_editor_view.dart';
import '../presentation/api_lab/response_view.dart';
import '../presentation/api_lab/runner_view.dart';
import '../data/services/api_lab/api_lab_service.dart';
import '../data/services/api_lab/postman_service.dart';

/// API Lab pages. Every PageNames route of this module must be registered here.
List<GetPage<dynamic>> apiLabPages() => [
      GetPage(name: PageNames.api, page: () => const ApiHomeView(), binding: ApiHomeBinding()),
      GetPage(name: PageNames.apiRequest, page: () => const RequestEditorView(), binding: RequestEditorBinding()),
      GetPage(name: PageNames.apiImport, page: () => const ImportView(), binding: ImportBinding()),
      GetPage(name: PageNames.apiEnvironments, page: () => const EnvironmentsView(), binding: EnvironmentsBinding()),
      GetPage(name: PageNames.apiRunner, page: () => const RunnerView(), binding: RunnerBinding()),
      GetPage(name: PageNames.apiHistory, page: () => const HistoryView(), binding: HistoryBinding()),
      GetPage(name: PageNames.apiCollection, page: () => const CollectionView(), binding: CollectionBinding()),
      GetPage(name: PageNames.apiSearch, page: () => const ApiSearchView(), binding: ApiSearchBinding()),
      GetPage(name: PageNames.apiResponse, page: () => const ResponseView(), binding: ResponseBinding()),
      GetPage(name: PageNames.apiPostman, page: () => const PostmanView(), binding: PostmanBinding()),
    ];

/// Called once at startup from InitBindings. Cheap: the encrypted API boxes are opened lazily on first use.
Future<void> registerApiLabServices() async {
  Get.put(ApiWorkspace(), permanent: true);
  Get.put(ApiHistoryStore(), permanent: true);
  Get.put(ApiLabService(), permanent: true);
  Get.put(PostmanService(), permanent: true);
  SearchService.to.register(ApiSearchProvider());
}
