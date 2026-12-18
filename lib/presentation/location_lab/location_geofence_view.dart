import 'dart:async';

import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:intl/intl.dart';

import '../../routes/app_pages.dart';
import '../../app/utils/custom_functions/logger.dart';
import '../../app/config/app_theme.dart';
import '../../app/config/tokens.dart';
import '../../app/utils/custom_widgets/df_components.dart';
import '../../app/utils/custom_widgets/df_io.dart';
import '../../app/utils/custom_widgets/df_page.dart';
import '../../data/repositories/location_lab/location_models.dart';
import '../../data/repositories/location_lab/location_prefs.dart';
import '../../data/repositories/location_lab/location_repository.dart';
import '../../domain/location_lab/geo.dart';
import '../../domain/location_lab/geofence.dart';
import '../../domain/location_lab/route_math.dart';
import '../../data/services/location_lab/actual_location.dart';
import '../../data/services/location_lab/location_session.dart';
import 'widgets/loc_map.dart';
import 'widgets/loc_widgets.dart';

enum FenceTestSource { manual, live, route }

enum MapTapTarget { geometry, testPoint }

/// LOC-S05 geofence tester: circle/polygon geometry, signed boundary distance and a calculated
/// enter/exit/dwell timeline from a manual test point, the live device position or the planned route.
/// Not a background geofencing service.
class LocationGeofenceController extends GetxController {
  final repo = LocationRepository.to;
  final svc = LocationSessionService.to;
  final prefs = LocationPrefs.to;

  final kind = FenceKind.circle.obs;
  final center = Rxn<GeoPoint>();
  final radiusM = 100.0.obs;
  final vertices = <GeoPoint>[].obs;
  final label = RxnString();
  final editingId = RxnString();

  final source = FenceTestSource.manual.obs;
  final tapTarget = MapTapTarget.geometry.obs;
  final dwellSec = 30.0.obs;
  final testPoint = Rxn<GeoPoint>();
  final liveFix = Rxn<ActualFix>();
  final liveStatus = Rxn<ActualLocStatus>();
  final liveRunning = false.obs;
  final timeline = <GeofenceTransition>[].obs;
  final signedM = RxnDouble();
  final uncertain = false.obs;

  GeofenceTracker? _tracker;
  StreamSubscription<ActualFix>? _liveSub;

  @override
  void onInit() {
    super.onInit();
    final d = prefs.geofenceDraft.value;
    final lat = LocRecord.dbl(d['lat']), lon = LocRecord.dbl(d['lon']);
    if (lat != null && lon != null && GeoPoint(lat, lon).isValid) center.value = GeoPoint(lat, lon);
    radiusM.value = (LocRecord.dbl(d['radiusM']) ?? 100)
        .clamp(GeofenceShape.minRadiusM, GeofenceShape.maxRadiusM)
        .toDouble();
    dwellSec.value = (LocRecord.dbl(d['dwellSec']) ?? 30).clamp(5, 600).toDouble();
    _init();
  }

  Future<void> _init() async {
    await repo.ensureLoaded();
    final a = Get.arguments;
    if (a is Map && a['geofenceId'] is String) {
      final g = repo.geofences.firstWhereOrNull((x) => x.id == a['geofenceId']);
      if (g != null) open(g);
    }
  }

  @override
  void onClose() {
    _liveSub?.cancel();
    super.onClose();
  }

  GeofenceShape? get shape {
    try {
      if (kind.value == FenceKind.circle) {
        return center.value == null ? null : CircleFence(center.value!, radiusM.value);
      }
      return vertices.length >= 3 ? PolygonFence(vertices.toList()) : null;
    } catch (_) {
      return null;
    }
  }

  void _geometryChanged() {
    _tracker = null;
    timeline.clear();
    signedM.value = null;
    prefs.geofenceDraft.save({
      if (center.value != null) 'lat': center.value!.lat,
      if (center.value != null) 'lon': center.value!.lon,
      'radiusM': radiusM.value,
      'dwellSec': dwellSec.value,
    });
    if (testPoint.value != null && source.value == FenceTestSource.manual) feedManual(testPoint.value!);
    if (source.value == FenceTestSource.route) runRoute();
  }

  void open(SavedGeofence g) {
    stopLive();
    editingId.value = g.id;
    label.value = g.label;
    kind.value = g.kind;
    center.value = g.center;
    radiusM.value = g.radiusM;
    vertices.assignAll(g.vertices);
    _geometryChanged();
  }

  void newFence() {
    stopLive();
    editingId.value = null;
    label.value = null;
    vertices.clear();
    _geometryChanged();
  }

  void setKind(FenceKind k) {
    kind.value = k;
    _geometryChanged();
  }

  void setRadius(double r) {
    radiusM.value = r.clamp(GeofenceShape.minRadiusM, GeofenceShape.maxRadiusM).toDouble();
    _geometryChanged();
  }

  void setDwell(double s) {
    dwellSec.value = s;
    _geometryChanged();
  }

  void onMapTap(GeoPoint p) {
    if (tapTarget.value == MapTapTarget.testPoint) {
      source.value = FenceTestSource.manual;
      feedManual(p);
      return;
    }
    if (kind.value == FenceKind.circle) {
      center.value = p;
    } else {
      vertices.add(p);
    }
    _geometryChanged();
  }

  void removeLastVertex() {
    if (vertices.isNotEmpty) vertices.removeLast();
    _geometryChanged();
  }

  Future<void> pickCenter() async {
    final r = await Get.toNamed(
      PageNames.locPicker,
      arguments: {'lat': center.value?.lat, 'lon': center.value?.lon, 'pointOnly': true, 'title': 'Geofence centre'},
    );
    if (r is Map && r['lat'] is double) {
      center.value = GeoPoint(r['lat'] as double, r['lon'] as double);
      _geometryChanged();
    }
  }

  Future<void> pickTestPoint() async {
    final r = await Get.toNamed(
      PageNames.locPicker,
      arguments: {
        'lat': testPoint.value?.lat,
        'lon': testPoint.value?.lon,
        'pointOnly': true,
        'title': 'Test position',
      },
    );
    if (r is Map && r['lat'] is double) {
      source.value = FenceTestSource.manual;
      feedManual(GeoPoint(r['lat'] as double, r['lon'] as double));
    }
  }

  GeofenceTracker? _ensureTracker() {
    final s = shape;
    if (s == null) return null;
    return _tracker ??= GeofenceTracker(s, dwellAfter: Duration(seconds: dwellSec.value.round()));
  }

  void _feed(GeoPoint p, {double? accuracyM, DateTime? at}) {
    final t = _ensureTracker();
    if (t == null) return;
    final out = t.feed(p, at ?? DateTime.now().toUtc(), accuracyM: accuracyM);
    timeline.addAll(out);
    if (timeline.length > 200) timeline.removeRange(0, timeline.length - 200);
    signedM.value = t.lastSignedM;
    uncertain.value = t.lastUncertain;
  }

  void feedManual(GeoPoint p) {
    testPoint.value = p;
    _feed(p);
  }

  void setSource(FenceTestSource s) {
    if (s != FenceTestSource.live) stopLive();
    source.value = s;
    _tracker = null;
    timeline.clear();
    signedM.value = null;
    if (s == FenceTestSource.route) runRoute();
    if (s == FenceTestSource.manual && testPoint.value != null) feedManual(testPoint.value!);
  }

  Future<void> startLive() async {
    final src = Get.find<ActualLocationSource>();
    final st = await src.request();
    liveStatus.value = st;
    if (st != ActualLocStatus.ready) return;
    _liveSub?.cancel();
    liveRunning.value = true;
    _liveSub = src.watch().listen(
      (f) {
        liveFix.value = f;
        _feed(f.point, accuracyM: f.accuracyM, at: f.time);
      },
      onError: (Object e) async {
        Logger.logs('geofence live: $e');
        liveRunning.value = false;
        liveStatus.value = await src.status();
        if (liveStatus.value == ActualLocStatus.ready) liveStatus.value = ActualLocStatus.error;
      },
      onDone: () => liveRunning.value = false,
    );
  }

  void stopLive() {
    _liveSub?.cancel();
    _liveSub = null;
    liveRunning.value = false;
  }

  RoutePlan? get routePlan {
    final pts = prefs.routePoints;
    if (pts.length < 2) return null;
    try {
      return RoutePlan.build(pts);
    } catch (_) {
      return null;
    }
  }

  void runRoute() {
    final s = shape;
    final p = routePlan;
    timeline.clear();
    if (s == null || p == null) return;
    timeline.assignAll(
      predictTransitions(
        p,
        s,
        speedKmh: prefs.routeSettings.speedKmh,
        dwellAfter: Duration(seconds: dwellSec.value.round()),
      ),
    );
    signedM.value = null;
  }

  Future<void> save(String name) async {
    try {
      final g = await repo.saveGeofence(
        label: name,
        kind: kind.value,
        center: center.value,
        radiusM: radiusM.value,
        vertices: vertices.toList(),
        replaceId: editingId.value,
      );
      editingId.value = g.id;
      label.value = g.label;
      DfFeedback.toast('Geofence saved');
    } catch (e) {
      Logger.logs('save geofence: $e');
      DfFeedback.toast('Could not save the geofence', error: true);
    }
  }

  Future<void> delete() async {
    final id = editingId.value;
    if (id == null) return;
    await repo.deleteGeofence(id);
    newFence();
    DfFeedback.toast('Geofence deleted');
  }
}

class LocationGeofenceBinding implements Bindings {
  @override
  void dependencies() {
    Get.put(LocationGeofenceController());
  }
}

class LocationGeofenceView extends GetView<LocationGeofenceController> {
  const LocationGeofenceView({super.key});

  @override
  Widget build(BuildContext context) {
    final c = controller;
    return Obx(() {
      final shape = c.shape;
      return DfPage(
        title: 'Geofence tester',
        toolId: 'loc.geofence',
        bottom: DfPrimaryBar(
          children: [
            if (c.source.value == FenceTestSource.live)
              c.liveRunning.value
                  ? OutlinedButton.icon(
                      onPressed: c.stopLive,
                      icon: const Icon(Icons.stop_rounded),
                      label: const Text('Stop live test'),
                    )
                  : FilledButton.icon(
                      onPressed: shape == null ? null : c.startLive,
                      icon: const Icon(Icons.my_location_rounded),
                      label: const Text('Start live test'),
                    )
            else if (c.source.value == FenceTestSource.route)
              FilledButton.icon(
                onPressed: shape == null || c.routePlan == null ? null : c.runRoute,
                icon: const Icon(Icons.route_rounded),
                label: const Text('Recalculate'),
              )
            else
              FilledButton.icon(
                onPressed: shape == null ? null : c.pickTestPoint,
                icon: const Icon(Icons.add_location_alt_outlined),
                label: const Text('Set test position'),
              ),
          ],
        ),
        body: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (c.repo.geofences.isNotEmpty) ...[
              DfChoiceChips<String?>(
                values: [null, ...c.repo.geofences.map((g) => g.id)],
                selected: c.editingId.value,
                label: (id) => id == null ? 'New' : c.repo.geofences.firstWhereOrNull((g) => g.id == id)?.label ?? '?',
                onSelected: (id) {
                  if (id == null) {
                    c.newFence();
                  } else {
                    final g = c.repo.geofences.firstWhereOrNull((x) => x.id == id);
                    if (g != null) c.open(g);
                  }
                },
              ),
              const SizedBox(height: 12),
            ],
            LocMap(
              markers: [
                if (c.kind.value == FenceKind.circle && c.center.value != null)
                  LocMarker(c.center.value!, MarkerRole.waypoint, label: 'C'),
                for (var i = 0; i < c.vertices.length && c.kind.value == FenceKind.polygon; i++)
                  LocMarker(c.vertices[i], MarkerRole.waypoint, label: '${i + 1}'),
                if (c.source.value == FenceTestSource.manual && c.testPoint.value != null)
                  LocMarker(c.testPoint.value!, MarkerRole.test),
                if (c.source.value == FenceTestSource.live && c.liveFix.value != null)
                  LocMarker(
                    c.liveFix.value!.point,
                    c.liveFix.value!.isMocked ? MarkerRole.live : MarkerRole.actual,
                    accuracyM: c.liveFix.value!.accuracyM,
                  ),
              ],
              route: c.source.value == FenceTestSource.route
                  ? c.prefs.routePoints.map((p) => GeoPoint(p.lat, p.lon)).toList()
                  : const [],
              fences: [?shape],
              fitKey: '${c.editingId.value}${c.kind.value}${c.center.value}${c.vertices.length}${c.source.value}',
              onTap: c.onMapTap,
            ),
            const SizedBox(height: 4),
            Wrap(
              spacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text('Map taps set:', style: context.tt.bodySmall),
                DfChoiceChips<MapTapTarget>(
                  values: MapTapTarget.values,
                  selected: c.tapTarget.value,
                  label: (t) => t == MapTapTarget.testPoint
                      ? 'Test position'
                      : (c.kind.value == FenceKind.circle ? 'Centre' : 'Add vertex'),
                  onSelected: (t) => c.tapTarget.value = t,
                ),
              ],
            ),
            const SizedBox(height: 12),
            _geometryCard(context),
            const SizedBox(height: 12),
            _resultCard(context),
            const SizedBox(height: 12),
            const DfBanner(
              'These transitions are calculated by DevFriend. They do not trigger or confirm another app\'s geofence callbacks, which depend on its provider, scheduling, accuracy and mock-location checks.',
              tone: DfTone.info,
            ),
          ],
        ),
      );
    });
  }

  Widget _geometryCard(BuildContext context) {
    final c = controller;
    return DfCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(c.label.value ?? 'New geofence', style: context.tt.titleMedium?.copyWith(fontWeight: FontWeight.w700)),
          const SizedBox(height: 8),
          SegmentedButton<FenceKind>(
            segments: const [
              ButtonSegment(value: FenceKind.circle, label: Text('Circle')),
              ButtonSegment(value: FenceKind.polygon, label: Text('Polygon')),
            ],
            selected: {c.kind.value},
            showSelectedIcon: false,
            onSelectionChanged: (s) => c.setKind(s.first),
          ),
          const SizedBox(height: 12),
          if (c.kind.value == FenceKind.circle) ...[
            CoordinateLine(point: c.center.value, caption: 'Centre'),
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                onPressed: c.pickCenter,
                icon: const Icon(Icons.edit_location_alt_outlined),
                label: const Text('Set centre'),
              ),
            ),
            DfSliderField(
              label: 'Radius',
              value: c.radiusM.value,
              min: GeofenceShape.minRadiusM,
              max: GeofenceShape.maxRadiusM,
              unit: 'm',
              onChanged: c.setRadius,
            ),
          ] else ...[
            Text(
              c.vertices.length < 3
                  ? 'Tap the map to add at least 3 vertices (${c.vertices.length} so far).'
                  : '${c.vertices.length} vertices.',
              style: context.tt.bodyMedium,
            ),
            if (c.vertices.isNotEmpty)
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton.icon(
                  onPressed: c.removeLastVertex,
                  icon: const Icon(Icons.undo_rounded),
                  label: const Text('Remove last vertex'),
                ),
              ),
          ],
          DfSliderField(
            label: 'Dwell after',
            value: c.dwellSec.value,
            min: 5,
            max: 600,
            unit: 's',
            onChanged: c.setDwell,
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              FilledButton.tonalIcon(
                onPressed: c.shape == null
                    ? null
                    : () async {
                        final n = await askText(
                          context,
                          title: 'Save geofence',
                          initial: c.label.value ?? '',
                          label: 'Name',
                        );
                        if (n != null) await c.save(n);
                      },
                icon: const Icon(Icons.bookmark_add_outlined),
                label: Text(c.editingId.value == null ? 'Save geofence' : 'Save changes'),
              ),
              if (c.editingId.value != null)
                TextButton.icon(
                  onPressed: () async {
                    if (await DfFeedback.confirm(
                      'Delete geofence?',
                      'This removes "${c.label.value}" from this device.',
                      confirm: 'Delete',
                      destructive: true,
                    )) {
                      await c.delete();
                    }
                  },
                  icon: const Icon(Icons.delete_outline_rounded),
                  label: const Text('Delete'),
                ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _resultCard(BuildContext context) {
    final c = controller;
    final d = c.signedM.value;
    final fmt = DateFormat.Hms();
    return DfCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text('Test position', style: context.tt.titleMedium?.copyWith(fontWeight: FontWeight.w700)),
          const SizedBox(height: 8),
          DfChoiceChips<FenceTestSource>(
            values: FenceTestSource.values,
            selected: c.source.value,
            label: (s) => switch (s) {
              FenceTestSource.manual => 'Manual point',
              FenceTestSource.live => 'Live device location',
              FenceTestSource.route => 'Planned route',
            },
            onSelected: c.setSource,
          ),
          const SizedBox(height: 8),
          if (c.source.value == FenceTestSource.live) ..._liveInfo(context),
          if (c.source.value == FenceTestSource.route && c.routePlan == null)
            Text('No route draft. Build one in the route simulator first.', style: context.tt.bodyMedium),
          if (c.source.value == FenceTestSource.route && c.routePlan != null)
            Text(
              'Predicted along the route draft at ${c.prefs.routeSettings.speedKmh.toStringAsFixed(0)} km/h (simulated times from start).',
              style: context.tt.bodySmall,
            ),
          if (d != null) ...[
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                LocStatusChip(
                  d <= 0 ? 'Inside' : 'Outside',
                  tone: d <= 0 ? DfTone.success : DfTone.neutral,
                  icon: d <= 0 ? Icons.login_rounded : Icons.logout_rounded,
                ),
                if (c.uncertain.value)
                  const LocStatusChip('Uncertain: accuracy overlaps boundary', tone: DfTone.warning),
              ],
            ),
            const SizedBox(height: 6),
            Text(
              'Signed distance to boundary: ${d.toStringAsFixed(1)} m (negative = inside)',
              style: AppTheme.mono(context, size: 13),
            ),
          ],
          const DfSectionHeader('Transition timeline'),
          if (c.timeline.isEmpty)
            Text(
              c.shape == null ? 'Define the geofence first.' : 'No positions evaluated yet.',
              style: context.tt.bodyMedium,
            )
          else
            for (final t in c.timeline.reversed.take(50))
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Wrap(
                  spacing: 8,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    LocStatusChip(
                      t.label.toUpperCase(),
                      tone: switch (t.kind) {
                        TransitionKind.enter => DfTone.success,
                        TransitionKind.exit => DfTone.warning,
                        TransitionKind.dwell => DfTone.info,
                        _ => DfTone.neutral,
                      },
                    ),
                    Text(
                      [
                        if (c.source.value == FenceTestSource.route)
                          't+${formatSimDuration(t.at.difference(DateTime.utc(2000)))}'
                        else
                          fmt.format(t.at.toLocal()),
                        if (t.routeDistanceM != null) 'at ${formatDistance(t.routeDistanceM!)}',
                        '${t.signedDistanceM.toStringAsFixed(1)} m',
                        if (t.uncertain) 'uncertain',
                      ].join(' · '),
                      style: context.tt.bodySmall,
                    ),
                  ],
                ),
              ),
        ],
      ),
    );
  }

  List<Widget> _liveInfo(BuildContext context) {
    final c = controller;
    final st = c.liveStatus.value;
    final src = Get.find<ActualLocationSource>();
    return [
      if (st != null && st != ActualLocStatus.ready)
        DfBanner(
          st.message,
          tone: DfTone.warning,
          action: switch (st) {
            ActualLocStatus.serviceOff => 'Open location settings',
            ActualLocStatus.deniedForever => 'Open app settings',
            ActualLocStatus.denied => 'Ask again',
            _ => null,
          },
          onAction: () => switch (st) {
            ActualLocStatus.serviceOff => src.openLocationSettings(),
            ActualLocStatus.deniedForever => src.openAppSettings(),
            _ => c.startLive(),
          },
        ),
      if (c.svc.isActive && !c.svc.isInterrupted)
        const Padding(
          padding: EdgeInsets.only(top: 8),
          child: DfBanner(
            'A DevFriend mock session is running, so live readings come from the mock provider and are marked as mock.',
            tone: DfTone.info,
          ),
        ),
      if (c.liveFix.value != null) ...[
        const SizedBox(height: 8),
        Text(
          '${c.liveFix.value!.isMocked ? 'Mock-flagged reading' : 'Device reading'} · ±${c.liveFix.value!.accuracyM.toStringAsFixed(0)} m',
          style: context.tt.bodySmall,
        ),
        SelectableText(CoordinateParser.format(c.liveFix.value!.point), style: AppTheme.mono(context)),
      ] else if (c.liveRunning.value)
        Text('Waiting for the first location fix…', style: context.tt.bodySmall),
      Text('Foreground only: readings stop when you leave this screen.', style: context.tt.bodySmall),
      SizedBox(height: DfTokens.s4),
    ];
  }
}
