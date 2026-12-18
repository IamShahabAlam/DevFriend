import 'package:get/get.dart';

import 'navigation.dart';
import 'app_pages.dart';
import '../domain/platform/contracts/location_engine.dart';
import '../app/service/getx_service/session_manager.dart';
import '../data/repositories/location_lab/location_prefs.dart';
import '../data/repositories/location_lab/location_repository.dart';
import '../presentation/location_lab/location_geofence_view.dart';
import '../presentation/location_lab/location_home_view.dart';
import '../presentation/location_lab/location_picker_view.dart';
import '../presentation/location_lab/location_route_view.dart';
import '../presentation/location_lab/location_saved_view.dart';
import '../presentation/location_lab/location_setup_view.dart';
import '../data/services/location_lab/actual_location.dart';
import '../presentation/location_lab/location_search.dart';
import '../data/services/location_lab/location_session.dart';

/// Location Lab pages. Every PageNames route of this module must be registered here.
List<GetPage<dynamic>> locationLabPages() => [
      GetPage(name: PageNames.location, page: () => const LocationHomeView(), binding: LocationHomeBinding()),
      GetPage(name: PageNames.locRoute, page: () => const LocationRouteView(), binding: LocationRouteBinding()),
      GetPage(name: PageNames.locGeofence, page: () => const LocationGeofenceView(), binding: LocationGeofenceBinding()),
      GetPage(name: PageNames.locSaved, page: () => const LocationSavedView(), binding: LocationSavedBinding()),
      GetPage(name: PageNames.locPicker, page: () => const LocationPickerView(), binding: LocationPickerBinding()),
      GetPage(name: PageNames.locSetup, page: () => const LocationSetupView(), binding: LocationSetupBinding()),
    ];

/// Called once at startup from InitBindings, after the core services and engines are ready.
/// Registers the mock-location SessionController (reconciled by SessionManager on launch/resume; it
/// reads the native engine's real state) and the places/routes search provider. Feature boxes open
/// lazily; only the small `tool_preferences` box is opened here for the remembered inputs.
Future<void> registerLocationLabServices() async {
  await LocationPrefs.openBox();
  Get.put(LocationPrefs(), permanent: true);
  Get.put(LocationRepository(), permanent: true);
  if (!Get.isRegistered<ActualLocationSource>()) Get.put<ActualLocationSource>(GeolocatorLocationSource(), permanent: true);
  final session = Get.put(LocationSessionService(Get.find<LocationEngine>()), permanent: true);
  SessionManager.to.register(session);
  SearchService.to.register(LocationSearchProvider());
}
