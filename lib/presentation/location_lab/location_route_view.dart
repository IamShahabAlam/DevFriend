import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../routes/app_pages.dart';
import '../../app/service/service_handler/settings_store.dart';
import '../../domain/platform/capability.dart';
import '../../domain/platform/contracts/location_engine.dart';
import '../../app/utils/custom_functions/logger.dart';
import '../../app/config/app_theme.dart';
import '../../app/config/tokens.dart';
import '../../app/utils/custom_widgets/df_components.dart';
import '../../app/utils/custom_widgets/df_io.dart';
import '../../app/utils/custom_widgets/df_local.dart';
import '../../app/utils/custom_widgets/df_page.dart';
import '../../data/repositories/location_lab/location_models.dart';
import '../../data/repositories/location_lab/location_prefs.dart';
import '../../data/repositories/location_lab/location_repository.dart';
import '../../domain/location_lab/geo.dart';
import '../../domain/location_lab/gpx_kml.dart';
import '../../domain/location_lab/route_math.dart';
import '../../data/services/location_lab/location_session.dart';
import 'start_gate.dart';
import 'widgets/loc_map.dart';
import 'widgets/loc_widgets.dart';

/// LOC-S03 route builder + LOC-S04 live playback / preview.
class LocationRouteController extends GetxController {
  final svc = LocationSessionService.to;
  final repo = LocationRepository.to;
  final prefs = LocationPrefs.to;

  final points = <RoutePoint>[].obs;
  final settings = const PlaybackSettings().obs;
  final source = RouteSource.manual.obs;
  final label = RxnString();
  final routeId = RxnString();
  final tapToAdd = false.obs;
  final loading = false.obs;
  final error = RxnString();
  final showDrift = false.obs;
  final liveSpeed = 25.0.obs;

  // Preview (Dart simulation; never touches system location).
  final previewing = false.obs;
  final previewFix = Rxn<SimFix>();
  final previewMultiplier = 1.obs;
  final previewTick = 0.obs;
  RouteSimulator? sim;
  Timer? _timer;
  Timer? _persistDebounce;

  @override
  void onInit() {
    super.onInit();
    points.assignAll(prefs.routePoints);
    settings.value = prefs.routeSettings;
    source.value = prefs.routeSource;
    label.value = prefs.routeLabel;
    routeId.value = prefs.routeId;
    liveSpeed.value = settings.value.speedKmh;
    _init();
  }

  Future<void> _init() async {
    await repo.ensureLoaded();
    final a = Get.arguments;
    if (a is Map && a['routeId'] is String) await openSaved(a['routeId'] as String);
    if (points.isEmpty && routeId.value != null) {
      // Large draft routes are remembered by id only.
      final r = repo.routeById(routeId.value!);
      if (r != null) await openSaved(r.id);
    }
    await svc.reconcile();
    final sp = svc.event.value.speedKmh;
    if (svc.isRoute && sp != null) liveSpeed.value = sp;
  }

  @override
  void onClose() {
    _timer?.cancel();
    _persistDebounce?.cancel();
    _persistNow();
    super.onClose();
  }

  Future<void> openSaved(String id) async {
    final r = repo.routeById(id);
    if (r == null) {
      error.value = 'That saved route no longer exists.';
      return;
    }
    loading.value = true;
    try {
      final pts = await repo.loadPoints(r);
      points.assignAll(pts);
      settings.value = r.settings;
      source.value = r.source;
      label.value = r.label;
      routeId.value = r.id;
      liveSpeed.value = r.settings.speedKmh;
      error.value = null;
      _persist();
    } catch (e) {
      Logger.logs('openSaved: $e');
      error.value = 'The saved route could not be read.';
    } finally {
      loading.value = false;
    }
  }

  void _persist() {
    _persistDebounce?.cancel();
    _persistDebounce = Timer(const Duration(milliseconds: 400), _persistNow);
  }

  void _persistNow() {
    prefs.saveRoute(points: points.toList(), settings: settings.value, source: source.value, label: label.value, routeId: routeId.value);
  }

  void _edited() {
    if (source.value != RouteSource.manual && routeId.value == null) source.value = RouteSource.manual;
    stopPreview();
    _persist();
  }

  RoutePlan? get plan {
    if (points.length < 2) return null;
    try {
      final timing = settings.value.useOriginalTiming && timingError == null;
      return RoutePlan.build(points, loop: settings.value.loop && !timing, useOriginalTiming: timing);
    } catch (_) {
      return null;
    }
  }

  bool get hasTimes => points.isNotEmpty && points.every((p) => p.timeMs != null);
  String? get timingError => validateTiming(points);

  bool get useTiming => settings.value.useOriginalTiming && timingError == null;

  // ── Editing ──
  void addPoint(GeoPoint p) {
    points.add(RoutePoint(p.lat, p.lon));
    _edited();
  }

  void removeAt(int i) {
    points.removeAt(i);
    _edited();
  }

  void move(int i, int delta) {
    final j = i + delta;
    if (j < 0 || j >= points.length) return;
    final p = points.removeAt(i);
    points.insert(j, p);
    _edited();
  }

  void setDwell(int i, int sec) {
    final p = points[i];
    points[i] = RoutePoint(p.lat, p.lon, dwellSec: sec.clamp(0, RouteLimits.maxDwellSec), altitudeM: p.altitudeM, timeMs: p.timeMs);
    _edited();
  }

  Future<GeoPoint?> pickPoint({GeoPoint? initial, String title = 'Choose point'}) async {
    final r = await Get.toNamed(PageNames.locPicker, arguments: {'lat': initial?.lat, 'lon': initial?.lon, 'pointOnly': true, 'title': title});
    if (r is Map && r['lat'] is double) return GeoPoint(r['lat'] as double, r['lon'] as double);
    return null;
  }

  Future<void> addViaPicker() async {
    final p = await pickPoint(title: points.isEmpty ? 'Choose start' : 'Add point');
    if (p != null) addPoint(p);
  }

  Future<void> editAt(int i) async {
    final old = points[i];
    final p = await pickPoint(initial: GeoPoint(old.lat, old.lon), title: 'Edit point ${i + 1}');
    if (p == null) return;
    points[i] = RoutePoint(p.lat, p.lon, dwellSec: old.dwellSec, altitudeM: old.altitudeM);
    _edited();
  }

  /// Text entry: one `lat, lon[, dwellSec]` per line. Returns an error for the first bad line.
  String? addFromText(String text) {
    final added = <RoutePoint>[];
    var n = 0;
    for (final raw in const LineSplitter().convert(text)) {
      n++;
      final line = raw.trim();
      if (line.isEmpty) continue;
      final parts = line.split(RegExp(r'\s*[,;]\s*|\s+'));
      int dwell = 0;
      String coords = line;
      if (parts.length == 3 && CoordinateParser.parseDecimal(parts[2]) != null) {
        final d = CoordinateParser.parseDecimal(parts[2])!;
        if (d < 0 || d > RouteLimits.maxDwellSec || d != d.roundToDouble()) return 'Line $n: dwell must be a whole number of seconds 0-600';
        dwell = d.toInt();
        coords = '${parts[0]}, ${parts[1]}';
      }
      final r = CoordinateParser.parse(coords);
      if (!r.isOk) return 'Line $n: ${r.error}';
      added.add(RoutePoint(r.point!.lat, r.point!.lon, dwellSec: dwell));
    }
    if (added.isEmpty) return 'No coordinates found';
    points.addAll(added);
    _edited();
    return null;
  }

  void clearRoute() {
    points.clear();
    source.value = RouteSource.manual;
    label.value = null;
    routeId.value = null;
    stopPreview();
    _persist();
  }

  void updateSettings(PlaybackSettings s) {
    settings.value = s;
    if (!svc.isRoute) liveSpeed.value = s.speedKmh;
    _persist();
  }

  RoutePlayback? buildPlayback() {
    final p = plan;
    if (p == null) return null;
    final s = settings.value;
    return RoutePlayback(
      points: points.toList(),
      speedKmh: s.speedKmh,
      intervalSec: s.intervalSec,
      loop: s.loop && !useTiming,
      accuracyM: s.accuracyM,
      restoreOnArrival: s.restoreOnArrival,
      useOriginalTiming: useTiming,
      driftRadiusM: s.driftRadiusM,
      driftSeed: s.driftSeed,
    );
  }

  // ── Native playback ──
  Future<void> start() async {
    error.value = null;
    final pb = buildPlayback();
    if (pb == null) {
      error.value = 'Add at least two distinct points.';
      return;
    }
    if (settings.value.useOriginalTiming && timingError != null) {
      DfFeedback.toast('Original timing unavailable (${timingError!}); using fixed speed.');
    }
    stopPreview();
    final gate = await checkMockPrerequisites();
    if (gate != StartGate.ready) return;
    final r = await svc.startRoute(pb);
    if (r is Err<void>) {
      error.value = r.code == null ? r.message : mockErrorText(r.code);
    } else {
      liveSpeed.value = pb.speedKmh;
    }
  }

  Future<void> _safe(Future<void> Function() f, String what) async {
    try {
      await f();
    } catch (e) {
      Logger.logs('$what: $e');
      DfFeedback.toast('Could not $what', error: true);
    }
  }

  Future<void> pause() => _safe(svc.pause, 'pause');
  Future<void> resume() => _safe(svc.resume, 'resume');
  Future<void> stop() => _safe(svc.stop, 'stop');
  Future<void> applySpeed() => _safe(() => svc.setSpeed(liveSpeed.value), 'change speed');
  Future<void> pauseFeed(int s) => _safe(() => svc.pauseFeed(s), 'pause the mock feed');

  Future<void> jump() async {
    final p = await pickPoint(title: 'Jump to (one-off location jump)');
    if (p != null) await _safe(() => svc.jumpTo(p), 'jump');
  }

  /// LOC-10: continue from the current simulated position via a new waypoint, then the remaining
  /// route. Restarts playback with the same settings (the new path is a manual straight segment).
  Future<void> rerouteVia() async {
    final e = svc.event.value;
    final p = svc.activePlan;
    final pb = svc.activeRoute.value;
    if (e.position == null || p == null || pb == null) {
      DfFeedback.toast('Rerouting needs a route started from this screen.', error: true);
      return;
    }
    final wp = await pickPoint(title: 'Detour waypoint');
    if (wp == null) return;
    final next = (e.waypointIndex ?? 1).clamp(1, p.vertexCount - 1);
    final rest = [for (var i = next; i < p.vertexCount; i++) p.vertex(i)];
    final newPts = [RoutePoint(e.position!.lat, e.position!.lon), RoutePoint(wp.lat, wp.lon), ...rest.map((v) => RoutePoint(v.lat, v.lon, dwellSec: v.dwellSec, altitudeM: v.altitudeM))];
    final r = await svc.startRoute(RoutePlayback(
      points: newPts,
      speedKmh: e.speedKmh ?? pb.speedKmh,
      intervalSec: pb.intervalSec,
      loop: false,
      accuracyM: pb.accuracyM,
      restoreOnArrival: pb.restoreOnArrival,
      driftRadiusM: pb.driftRadiusM,
      driftSeed: pb.driftSeed,
    ));
    if (r is Err<void>) {
      error.value = r.message;
    } else {
      points.assignAll(newPts);
      source.value = RouteSource.manual;
      routeId.value = null;
      _persist();
      DfFeedback.toast('Rerouted via detour waypoint');
    }
  }

  // ── Preview ──
  void startPreview() {
    final p = plan;
    if (p == null) {
      error.value = 'Add at least two distinct points.';
      return;
    }
    try {
      sim = RouteSimulator(p, speedKmh: settings.value.speedKmh);
    } catch (e) {
      error.value = '$e';
      return;
    }
    previewFix.value = sim!.current();
    previewing.value = true;
    _timer?.cancel();
    _timer = Timer.periodic(const Duration(seconds: 1), (_) {
      final s = sim;
      if (s == null) return;
      s.advance(1000 * previewMultiplier.value);
      previewFix.value = s.current();
      previewTick.value++;
      if (s.arrived) _timer?.cancel();
    });
  }

  void stopPreview() {
    _timer?.cancel();
    _timer = null;
    previewing.value = false;
    previewFix.value = null;
    sim = null;
  }

  // ── Save / export ──
  Future<void> save(String name) async {
    try {
      final r = await repo.saveRoute(label: name, points: points.toList(), source: source.value, settings: settings.value, replaceId: routeId.value);
      routeId.value = r.id;
      label.value = r.label;
      _persist();
      DfFeedback.toast('Route saved');
    } catch (e) {
      Logger.logs('save route: $e');
      DfFeedback.toast('Could not save the route', error: true);
    }
  }

  Future<void> export({required bool kml}) async {
    if (points.length < 2) return;
    final name = label.value ?? 'DevFriend route';
    final track = ExportTrack(name: name, points: points.toList());
    final text = kml ? GeoFiles.toKml(name: name, tracks: [track]) : GeoFiles.toGpx(name: name, tracks: [track]);
    final safe = name.replaceAll(RegExp(r'[^A-Za-z0-9_-]+'), '_');
    await DfFeedback.shareBytes(utf8.encode(text), '$safe.${kml ? 'kml' : 'gpx'}', mime: kml ? 'application/vnd.google-earth.kml+xml' : 'application/gpx+xml');
  }
}

class LocationRouteBinding implements Bindings {
  @override
  void dependencies() {
    Get.put(LocationRouteController());
  }
}

class LocationRouteView extends GetView<LocationRouteController> {
  const LocationRouteView({super.key});

  @override
  Widget build(BuildContext context) {
    final c = controller;
    return Obx(() {
      final live = c.svc.isRoute;
      final cap = c.svc.capability.value;
      return DfPage(
        title: live ? 'Route playback' : 'Route simulator',
        toolId: 'loc.route',
        bottom: _bottom(context, live, cap),
        body: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const MockCapabilityBanner(),
            if (c.svc.notice.value != null) ...[
              DfBanner(c.svc.notice.value!, tone: DfTone.success, action: 'Dismiss', onAction: () => c.svc.notice.value = null),
              const SizedBox(height: 12),
            ],
            if (c.loading.value) const LinearProgressIndicator(),
            _map(context, live),
            const SizedBox(height: 12),
            if (live) ...[
              const LiveSessionCard(),
              const SizedBox(height: 12),
              _liveControls(context),
              const SizedBox(height: 12),
            ],
            if (c.previewing.value) ...[_previewCard(context), const SizedBox(height: 12)],
            if (c.error.value != null) ...[DfBanner(c.error.value!, tone: DfTone.error), const SizedBox(height: 12)],
            _pointsCard(context, live),
            const SizedBox(height: 12),
            _movementCard(context, live),
            const SizedBox(height: 12),
            _summaryCard(context),
            const SizedBox(height: 12),
            DfOutputActions(
              onSave: c.points.length < 2
                  ? null
                  : () async {
                      final name = await askText(context, title: c.routeId.value == null ? 'Save route' : 'Save route (updates the saved copy)', initial: c.label.value ?? '', label: 'Route name');
                      if (name != null) await c.save(name);
                    },
              onReset: c.points.isEmpty || live
                  ? null
                  : () async {
                      if (await DfFeedback.confirm('Clear route?', 'Removes all points from the draft. Saved routes are not affected.', confirm: 'Clear', destructive: true)) c.clearRoute();
                    },
              extra: [
                OutlinedButton.icon(onPressed: c.points.length < 2 ? null : () => c.export(kml: false), icon: const Icon(Icons.ios_share_rounded, size: 18), label: const Text('Export GPX')),
                OutlinedButton.icon(onPressed: c.points.length < 2 ? null : () => c.export(kml: true), icon: const Icon(Icons.ios_share_rounded, size: 18), label: const Text('Export KML')),
                OutlinedButton.icon(onPressed: () => Get.toNamed(PageNames.locSaved), icon: const Icon(Icons.folder_open_rounded, size: 18), label: const Text('Saved & import')),
              ],
            ),
            if (cap?.status == CapabilityStatus.notSupported) ...[
              const SizedBox(height: 12),
              const DfBanner(
                'Preview mode only: the device location is not changed. To test in the iOS Simulator, export GPX and use Xcode > Debug > Simulate Location (or add the GPX to the scheme).',
                tone: DfTone.info,
              ),
            ],
          ],
        ),
      );
    });
  }

  Widget _map(BuildContext context, bool live) {
    final c = controller;
    final pts = c.points;
    final e = c.svc.event.value;
    final route = <GeoPoint>[for (final p in pts) GeoPoint(p.lat, p.lon)];
    final plan = c.plan;
    if (plan != null && plan.closed) route.add(route.first);
    final s = c.settings.value;
    final drift = c.showDrift.value && s.driftRadiusM > 0 && pts.isNotEmpty ? SeededDrift.preview(GeoPoint(pts.first.lat, pts.first.lon), seed: s.driftSeed, radiusM: s.driftRadiusM, count: 30) : const <GeoPoint>[];
    final markers = <LocMarker>[
      for (var i = 0; i < pts.length; i++) LocMarker(GeoPoint(pts[i].lat, pts[i].lon), MarkerRole.waypoint, label: i == 0 ? 'A' : (i == pts.length - 1 ? 'B' : '$i')),
      if (live && e.position != null) LocMarker(GeoPoint(e.position!.lat, e.position!.lon), MarkerRole.live, accuracyM: e.position!.accuracyM),
      if (c.previewFix.value != null) LocMarker(c.previewFix.value!.point, MarkerRole.test, label: 'P'),
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        LocMap(
          markers: markers,
          route: route,
          drift: drift,
          fitKey: '${pts.length}-${pts.isEmpty ? '' : pts.first}',
          onTap: c.tapToAdd.value && !live ? c.addPoint : null,
        ),
        if (!live)
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Tap map to add points'),
            value: c.tapToAdd.value,
            onChanged: (v) => c.tapToAdd.value = v,
          ),
      ],
    );
  }

  Widget _liveControls(BuildContext context) {
    final c = controller;
    final st = c.svc.state;
    final timed = c.svc.activeRoute.value?.useOriginalTiming == true;
    return DfCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text('Playback controls', style: context.tt.titleMedium?.copyWith(fontWeight: FontWeight.w700)),
          const SizedBox(height: 8),
          if (timed)
            Text('Original track timing is in use; speed changes are disabled.', style: context.tt.bodySmall)
          else ...[
            DfSliderField(label: 'Movement speed', value: c.liveSpeed.value, min: 0, max: RouteLimits.maxSpeedKmh, unit: 'km/h', onChanged: (v) => c.liveSpeed.value = v),
            Text(c.liveSpeed.value == 0 ? '0 km/h holds the current position (no ETA).' : _mph(c.liveSpeed.value), style: context.tt.bodySmall),
            Align(
              alignment: Alignment.centerLeft,
              child: OutlinedButton(onPressed: c.liveSpeed.value == c.svc.event.value.speedKmh ? null : c.applySpeed, child: const Text('Apply speed')),
            ),
          ],
          const SizedBox(height: 8),
          Wrap(spacing: 8, runSpacing: 0, children: [
            OutlinedButton.icon(
              onPressed: st == MockState.feedPaused
                  ? null
                  : () async {
                      final s = await pickFeedPause(context);
                      if (s != null) await c.pauseFeed(s);
                    },
              icon: const Icon(Icons.signal_cellular_connected_no_internet_0_bar_rounded, size: 18),
              label: const Text('Pause mock feed'),
            ),
            OutlinedButton.icon(onPressed: c.jump, icon: const Icon(Icons.open_with_rounded, size: 18), label: const Text('Location jump')),
            if (!timed) OutlinedButton.icon(onPressed: c.rerouteVia, icon: const Icon(Icons.alt_route_rounded, size: 18), label: const Text('Reroute via waypoint')),
          ]),
          const SizedBox(height: 6),
          Text('Playback continues on the route after a jump.', style: context.tt.bodySmall),
        ],
      ),
    );
  }

  String _mph(double kmh) => SettingsStore.to.distanceUnit.value == 'mi' ? '≈ ${(kmh / 1.609344).toStringAsFixed(1)} mph' : '${(kmh / 3.6).toStringAsFixed(2)} m/s';

  Widget _previewCard(BuildContext context) {
    final c = controller;
    c.previewTick.value; // rebuild every tick
    final s = c.sim;
    if (s == null) return const SizedBox.shrink();
    final total = s.plan.totalM;
    final pct = total <= 0 ? 1.0 : (s.traveledM / total).clamp(0.0, 1.0);
    return DfCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Wrap(spacing: 8, runSpacing: 4, crossAxisAlignment: WrapCrossAlignment.center, children: [
            Text('Route preview', style: context.tt.titleMedium?.copyWith(fontWeight: FontWeight.w700)),
            LocStatusChip(s.arrived ? 'Preview arrived' : 'Preview · ${s.phase.name}', tone: DfTone.neutral),
          ]),
          const SizedBox(height: 6),
          const DfBanner('Preview only: DevFriend is not changing the device location.', tone: DfTone.info),
          const SizedBox(height: 8),
          Semantics(label: 'Preview progress ${(pct * 100).toStringAsFixed(0)} percent', child: LinearProgressIndicator(value: pct, minHeight: 8)),
          const SizedBox(height: 4),
          Text('${(pct * 100).toStringAsFixed(1)}% · ${formatDistance(s.traveledM)} of ${formatDistance(total)} · lap ${s.lap + 1}', style: context.tt.bodySmall),
          Text('Simulated time left: ${formatSimDuration(s.remaining)}', style: context.tt.bodySmall),
          if (c.previewFix.value != null) SelectableText(CoordinateParser.format(c.previewFix.value!.point), style: AppTheme.mono(context)),
          const SizedBox(height: 8),
          DfChoiceChips<int>(values: const [1, 10, 60], selected: c.previewMultiplier.value, label: (v) => v == 1 ? 'Real time' : '×$v (accelerated)', onSelected: (v) => c.previewMultiplier.value = v),
        ],
      ),
    );
  }

  Widget _pointsCard(BuildContext context, bool live) {
    final c = controller;
    final pts = c.points;
    return DfCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text('Route points', style: context.tt.titleMedium?.copyWith(fontWeight: FontWeight.w700)),
          const SizedBox(height: 4),
          Text(
            c.source.value == RouteSource.manual
                ? 'Manual straight-line (geodesic) segments: not a road route. Road routing needs a configured routing provider; none is configured.'
                : '${c.source.value.label}${c.label.value == null ? '' : ': ${c.label.value}'}',
            style: context.tt.bodySmall,
          ),
          const SizedBox(height: 8),
          if (pts.isEmpty) Text('No points yet. Add a start and destination.', style: context.tt.bodyMedium),
          if (pts.length > 200)
            Text('${pts.length} points (imported). Individual editing is shown for routes up to 200 points.', style: context.tt.bodyMedium)
          else
            for (var i = 0; i < pts.length; i++) _pointRow(context, i, pts[i], live),
          const SizedBox(height: 8),
          if (!live)
            Wrap(spacing: 8, runSpacing: 0, children: [
              FilledButton.tonalIcon(onPressed: c.addViaPicker, icon: const Icon(Icons.add_location_alt_outlined), label: Text(pts.isEmpty ? 'Add start' : 'Add point')),
              OutlinedButton.icon(onPressed: () => _textEntry(context), icon: const Icon(Icons.notes_rounded), label: const Text('Add from text')),
            ]),
        ],
      ),
    );
  }

  Widget _pointRow(BuildContext context, int i, RoutePoint p, bool live) {
    final c = controller;
    final n = c.points.length;
    final tag = i == 0 ? 'A' : (i == n - 1 ? 'B' : '$i');
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        children: [
          Container(
            width: 32,
            height: 32,
            alignment: Alignment.center,
            decoration: BoxDecoration(color: context.df.module('LOC').bg, shape: BoxShape.circle),
            child: Text(tag, style: TextStyle(color: context.df.module('LOC').fg, fontWeight: FontWeight.w800)),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(CoordinateParser.format(GeoPoint(p.lat, p.lon), precision: 5), style: AppTheme.mono(context, size: 13)),
                Text(
                  [
                    i == 0 ? 'Start' : (i == n - 1 ? 'Destination' : 'Waypoint $i'),
                    if (p.dwellSec > 0) 'stop ${p.dwellSec} s',
                    if (p.timeMs != null) 'timed',
                  ].join(' · '),
                  style: context.tt.bodySmall,
                ),
              ],
            ),
          ),
          if (!live)
            PopupMenuButton<String>(
              tooltip: 'Point actions',
              onSelected: (v) async {
                switch (v) {
                  case 'edit':
                    await c.editAt(i);
                  case 'dwell':
                    if (!context.mounted) return;
                    final s = await askText(context, title: 'Stop duration at $tag', initial: '${p.dwellSec}', label: 'Seconds (0-600)', confirm: 'Set');
                    final v = int.tryParse(s?.trim() ?? '');
                    if (v == null || v < 0 || v > 600) {
                      if (s != null) DfFeedback.toast('Enter a whole number 0-600', error: true);
                      return;
                    }
                    c.setDwell(i, v);
                  case 'up':
                    c.move(i, -1);
                  case 'down':
                    c.move(i, 1);
                  case 'remove':
                    c.removeAt(i);
                }
              },
              itemBuilder: (_) => [
                const PopupMenuItem(value: 'edit', child: Text('Edit coordinates')),
                const PopupMenuItem(value: 'dwell', child: Text('Set stop (dwell) time')),
                if (i > 0) const PopupMenuItem(value: 'up', child: Text('Move up')),
                if (i < n - 1) const PopupMenuItem(value: 'down', child: Text('Move down')),
                const PopupMenuItem(value: 'remove', child: Text('Remove')),
              ],
            ),
        ],
      ),
    );
  }

  Future<void> _textEntry(BuildContext context) async {
    await showDialog<void>(
      context: context,
      builder: (ctx) => DfLocal<PointsTextController>(
        create: PointsTextController.new,
        builder: (c) => AlertDialog(
          title: const Text('Add points from text'),
          content: SingleChildScrollView(
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              const Text('One point per line: latitude, longitude[, stop seconds]'),
              const SizedBox(height: 8),
              TextField(controller: c.text, minLines: 4, maxLines: 10, style: AppTheme.mono(ctx), decoration: InputDecoration(hintText: '51.5007, -0.1246\n51.5033, -0.1196, 30', errorText: c.error, errorMaxLines: 3)),
            ]),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
            FilledButton(
              onPressed: () {
                final e = controller.addFromText(c.text.text);
                if (e == null) {
                  Navigator.pop(ctx);
                } else {
                  c.showError(e);
                }
              },
              child: const Text('Add'),
            ),
          ],
        ),
      ),
    );
  }

  Widget _movementCard(BuildContext context, bool live) {
    final c = controller;
    final s = c.settings.value;
    final timedOk = c.hasTimes && c.timingError == null;
    return DfCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text('Movement settings', style: context.tt.titleMedium?.copyWith(fontWeight: FontWeight.w700)),
          if (live) Text('Changes here apply to the next start; use Playback controls for the running session.', style: context.tt.bodySmall),
          const SizedBox(height: 8),
          DfChoiceChips<SpeedPreset>(
            values: SpeedPreset.values,
            selected: SpeedPreset.of(s.speedKmh),
            label: (p) => p == SpeedPreset.custom ? 'Custom' : '${p.label} ${p.kmh.toStringAsFixed(0)}',
            onSelected: (p) => c.updateSettings(s.copyWith(speedKmh: p.kmh)),
          ),
          const SizedBox(height: 8),
          DfSliderField(label: 'Speed', value: s.speedKmh, min: 0, max: RouteLimits.maxSpeedKmh, unit: 'km/h', onChanged: (v) => c.updateSettings(s.copyWith(speedKmh: v))),
          Text(s.speedKmh == 0 ? '0 km/h is a stationary hold at the start.' : _mph(s.speedKmh), style: context.tt.bodySmall),
          DfSliderField(label: 'Update interval', value: s.intervalSec.toDouble(), min: 1, max: 60, divisions: 59, unit: 's', onChanged: (v) => c.updateSettings(s.copyWith(intervalSec: v.round()))),
          DfSliderField(label: 'Reported accuracy', value: s.accuracyM, min: 1, max: 1000, unit: 'm', onChanged: (v) => c.updateSettings(s.copyWith(accuracyM: v))),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Loop route'),
            subtitle: const Text('Off by default. Loops return to the start along a closing segment.'),
            value: s.loop && !c.useTiming,
            onChanged: c.useTiming ? null : (v) => c.updateSettings(s.copyWith(loop: v)),
          ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Restore actual location on arrival'),
            subtitle: const Text('Otherwise the final position is held until you stop.'),
            value: s.restoreOnArrival,
            onChanged: (v) => c.updateSettings(s.copyWith(restoreOnArrival: v)),
          ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Use original track timing'),
            subtitle: Text(timedOk ? 'Replays recorded timestamps; speed, stops and loop are ignored.' : (c.hasTimes ? 'Unavailable: ${c.timingError}' : 'Needs a timed GPX track or recording.')),
            value: s.useOriginalTiming && timedOk,
            onChanged: timedOk ? (v) => c.updateSettings(s.copyWith(useOriginalTiming: v)) : null,
          ),
          DfAdvancedSection(
            title: 'GPS drift',
            summary: s.driftRadiusM == 0 ? 'Off' : 'Radius ${s.driftRadiusM.toStringAsFixed(0)} m · seed ${s.driftSeed}',
            children: [
              DfSliderField(label: 'Drift radius', value: s.driftRadiusM, min: 0, max: RouteLimits.maxDriftM, unit: 'm', onChanged: (v) => c.updateSettings(s.copyWith(driftRadiusM: v))),
              Row(children: [
                Expanded(child: Text('Seed ${s.driftSeed} (same seed = same drift sequence)', style: context.tt.bodySmall)),
                TextButton(onPressed: () => c.updateSettings(s.copyWith(driftSeed: (s.driftSeed * 1103515245 + 12345) & 0x7FFFFFFF)), child: const Text('New seed')),
              ]),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Show drift preview at start'),
                value: c.showDrift.value,
                onChanged: s.driftRadiusM == 0 ? null : (v) => c.showDrift.value = v,
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _summaryCard(BuildContext context) {
    final c = controller;
    final plan = c.plan;
    final s = c.settings.value;
    if (plan == null) return const SizedBox.shrink();
    final miles = SettingsStore.to.distanceUnit.value == 'mi';
    return LayoutBuilder(builder: (context, cons) {
      final w = cons.maxWidth >= 300 ? (cons.maxWidth - 8) / 2 : cons.maxWidth;
      Widget t(String l, String v, [String? cap]) => SizedBox(width: w, child: DfStatTile(label: l, value: v, caption: cap));
      final dur = c.useTiming ? Duration(milliseconds: c.points.last.timeMs! - c.points.first.timeMs!) : plan.duration(s.speedKmh);
      return Wrap(spacing: 8, runSpacing: 8, children: [
        t('Distance', formatDistance(plan.totalM, miles: miles), plan.closed ? 'per lap (geodesic)' : 'geodesic'),
        t('Simulated duration', formatSimDuration(dur), 'not a traffic ETA'),
        t('Points', '${c.points.length}', plan.points.length != c.points.length ? '${c.points.length - plan.points.length} duplicate(s) merged' : null),
        t('Stops', '${plan.totalDwellSec} s', 'total dwell'),
      ]);
    });
  }

  Widget _bottom(BuildContext context, bool live, Capability? cap) {
    final c = controller;
    final svc = c.svc;
    if (live) {
      final paused = svc.state == MockState.paused;
      final arrived = svc.state == MockState.arrived;
      return DfPrimaryBar(children: [
        OutlinedButton.icon(
          onPressed: arrived || svc.busy.value ? null : (paused ? c.resume : c.pause),
          icon: Icon(paused ? Icons.play_arrow_rounded : Icons.pause_rounded),
          label: Text(paused ? 'Resume' : 'Pause'),
        ),
        FilledButton.icon(
          style: FilledButton.styleFrom(backgroundColor: context.df.error, foregroundColor: context.cs.onError),
          onPressed: svc.busy.value ? null : c.stop,
          icon: const Icon(Icons.stop_rounded),
          label: const Text('Stop'),
        ),
      ]);
    }
    if (c.previewing.value) {
      return DfPrimaryBar(children: [OutlinedButton.icon(onPressed: c.stopPreview, icon: const Icon(Icons.stop_rounded), label: const Text('Stop preview'))]);
    }
    final ready = c.plan != null;
    final notSupported = cap?.status == CapabilityStatus.notSupported;
    final otherSession = svc.isActive && !svc.isInterrupted; // static session running
    return DfPrimaryBar(children: [
      OutlinedButton.icon(onPressed: ready ? c.startPreview : null, icon: const Icon(Icons.visibility_outlined), label: const Text('Preview')),
      if (!notSupported)
        FilledButton.icon(
          onPressed: !ready || svc.busy.value ? null : c.start,
          icon: const Icon(Icons.play_arrow_rounded),
          label: Text(otherSession ? 'Replace & start' : 'Start route'),
        ),
    ]);
  }
}


/// Local state of the "Add points from text" dialog; disposed only after its closing animation.
class PointsTextController extends GetxController {
  final text = TextEditingController();
  String? error;

  void showError(String message) {
    error = message;
    update();
  }

  @override
  void onClose() {
    text.dispose();
    super.onClose();
  }
}
