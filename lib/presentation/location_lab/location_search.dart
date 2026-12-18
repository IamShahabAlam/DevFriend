import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../routes/navigation.dart';
import '../../routes/app_pages.dart';
import '../../data/repositories/location_lab/location_repository.dart';
import '../../domain/location_lab/geo.dart';
import '../../domain/location_lab/route_math.dart';

/// Global search over saved places, routes and geofences (local only).
class LocationSearchProvider implements SearchProvider {
  @override
  String get label => 'Places & routes';

  @override
  Future<List<SearchHit>> search(String query, {int limit = 20}) async {
    final q = query.trim().toLowerCase();
    if (q.isEmpty) return const [];
    final repo = LocationRepository.to;
    await repo.ensureLoaded();
    final hits = <SearchHit>[];
    for (final p in repo.places) {
      final coords = CoordinateParser.format(p.point, precision: 5);
      if (p.label.toLowerCase().contains(q) || coords.contains(q)) {
        hits.add(SearchHit(
          title: p.label,
          subtitle: 'Saved place · $coords',
          module: 'LOC',
          icon: Icons.place_rounded,
          onOpen: () => Get.toNamed(PageNames.location, arguments: {'placeId': p.id}),
        ));
      }
    }
    for (final r in repo.routes) {
      if (r.label.toLowerCase().contains(q) || (q.length >= 3 && 'route'.contains(q))) {
        hits.add(SearchHit(
          title: r.label,
          subtitle: 'Saved route · ${r.pointCount} points · ${formatDistance(r.distanceM)}',
          module: 'LOC',
          icon: Icons.route_rounded,
          onOpen: () => Get.toNamed(PageNames.locRoute, arguments: {'routeId': r.id}),
        ));
      }
    }
    for (final g in repo.geofences) {
      if (g.label.toLowerCase().contains(q) || (q.length >= 3 && 'geofence'.contains(q))) {
        hits.add(SearchHit(
          title: g.label,
          subtitle: 'Saved geofence · ${g.kind.name}',
          module: 'LOC',
          icon: Icons.radar_rounded,
          onOpen: () => Get.toNamed(PageNames.locGeofence, arguments: {'geofenceId': g.id}),
        ));
      }
    }
    return hits.take(limit).toList();
  }
}
