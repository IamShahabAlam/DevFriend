import 'package:get/get.dart';

import '../../app/navigation.dart';
import '../../app/routes/app_pages.dart';
import '../../core/platform/contracts/location_engine.dart';
import '../../core/sessions/session_manager.dart';
import 'data/location_prefs.dart';
import 'data/location_repository.dart';
import 'location_geofence_view.dart';
import 'location_home_view.dart';
import 'location_picker_view.dart';
import 'location_route_view.dart';
import 'location_saved_view.dart';
import 'location_setup_view.dart';
import 'services/actual_location.dart';
import 'services/location_search.dart';
import 'services/location_session.dart';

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
