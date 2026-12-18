import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:get/get.dart';

import '../../routes/app_pages.dart';
import '../../domain/platform/capability.dart';
import '../../domain/platform/contracts/location_engine.dart';
import '../../app/utils/custom_functions/logger.dart';
import '../../app/config/tokens.dart';
import '../../app/utils/custom_widgets/df_components.dart';
import '../../app/utils/custom_widgets/df_io.dart';
import '../../app/utils/custom_widgets/df_page.dart';
import '../../data/repositories/location_lab/location_prefs.dart';
import '../../data/repositories/location_lab/location_repository.dart';
import '../../domain/location_lab/geo.dart';
import '../../domain/location_lab/route_math.dart';
import '../../data/services/location_lab/actual_location.dart';
import '../../data/services/location_lab/location_session.dart';
import 'start_gate.dart';
import 'widgets/loc_map.dart';
import 'widgets/loc_widgets.dart';

enum LocMode { static, route, geofence }

/// LOC-S01: Location overview with Static / Route / Geofence modes.
class LocationHomeController extends GetxController {
  final svc = LocationSessionService.to;
  final repo = LocationRepository.to;
  final prefs = LocationPrefs.to;

  final mode = LocMode.static.obs;
  final draft = Rxn<GeoPoint>();
  final accuracyM = 10.0.obs;
  final intervalSec = 1.obs;
  final altitudeM = RxnDouble();
  final bearingDeg = RxnDouble();
  final actual = Rxn<ActualFix>();
  final actualStatus = Rxn<ActualLocStatus>();
  final error = RxnString();

  /// Typed or pasted `latitude, longitude` (decimal or DMS), validated before it becomes the draft.
  final coordText = TextEditingController();
  final coordErr = RxnString();

  @override
  void onInit() {
    super.onInit();
    mode.value = LocMode.values.firstWhere((m) => m.name == prefs.mode.value, orElse: () => LocMode.static);
    draft.value = prefs.staticPoint;
    accuracyM.value = prefs.staticAccuracy;
    intervalSec.value = prefs.staticInterval;
    altitudeM.value = prefs.staticAltitude;
    bearingDeg.value = prefs.staticBearing;
    _init();
  }

  Future<void> _init() async {
    try {
      await repo.ensureLoaded();
      final args = Get.arguments;
      if (args is Map && args['placeId'] is String) {
        final p = repo.placeById(args['placeId'] as String);
        if (p != null) {
          setMode(LocMode.static);
          setDraft(p.point, accuracy: p.accuracyM);
        }
      }
      await svc.reconcile();
    } catch (e) {
      Logger.logs('LocationHome init: $e');
    }
  }

  @override
  void onClose() {
    coordText.dispose();
    super.onClose();
  }

  /// Applies typed/pasted coordinates to the draft. Returns false (with [coordErr]) when invalid.
  bool applyTyped(String input) {
    final r = CoordinateParser.parse(input);
    if (!r.isOk) {
      coordErr.value = r.error;
      return false;
    }
    coordErr.value = null;
    coordText.clear();
    setDraft(r.point!);
    return true;
  }

  Future<void> pasteCoordinates() async {
    try {
      final d = await Clipboard.getData(Clipboard.kTextPlain);
      final t = d?.text?.trim() ?? '';
      coordText.text = t;
      if (t.isEmpty) {
        coordErr.value = 'The clipboard has no text.';
        return;
      }
      applyTyped(t);
    } catch (e) {
      Logger.logs('paste coordinates: $e');
      coordErr.value = 'The clipboard could not be read.';
    }
  }

  void setMode(LocMode m) {
    mode.value = m;
    prefs.mode.save(m.name);
  }

  void setDraft(GeoPoint p, {double? accuracy, int? interval, double? altitude, double? bearing, bool clearOptional = false}) {
    draft.value = p;
    if (accuracy != null) accuracyM.value = accuracy.clamp(1, 1000).toDouble();
    if (interval != null) intervalSec.value = interval.clamp(1, 60);
    if (clearOptional) {
      altitudeM.value = altitude;
      bearingDeg.value = bearing;
    }
    _persist();
  }

  void _persist() => prefs.saveStatic(point: draft.value, accuracyM: accuracyM.value, intervalSec: intervalSec.value, altitudeM: altitudeM.value, bearingDeg: bearingDeg.value);

  MockFix? get draftFix => draft.value == null
      ? null
      : MockFix(lat: draft.value!.lat, lon: draft.value!.lon, accuracyM: accuracyM.value, altitudeM: altitudeM.value, bearingDeg: bearingDeg.value);

  /// The running static fix differs from the edited draft (Apply needed).
  bool get draftDiffers {
    final pos = svc.event.value.position;
    final d = draftFix;
    if (pos == null || d == null) return false;
    return pos.lat != d.lat || pos.lon != d.lon || pos.accuracyM != d.accuracyM || pos.altitudeM != d.altitudeM || pos.bearingDeg != d.bearingDeg;
  }

  Future<void> openPicker() async {
    final r = await Get.toNamed(PageNames.locPicker, arguments: {
      'lat': draft.value?.lat,
      'lon': draft.value?.lon,
      'accuracyM': accuracyM.value,
      'intervalSec': intervalSec.value,
      'altitudeM': altitudeM.value,
      'bearingDeg': bearingDeg.value,
      'title': 'Choose mock location',
    });
    if (r is Map && r['lat'] is double) {
      setDraft(GeoPoint(r['lat'] as double, r['lon'] as double),
          accuracy: r['accuracyM'] as double?, interval: r['intervalSec'] as int?, altitude: r['altitudeM'] as double?, bearing: r['bearingDeg'] as double?, clearOptional: true);
    }
  }

  Future<void> start() async {
    error.value = null;
    final fix = draftFix;
    if (fix == null) {
      error.value = 'Choose a location first.';
      return;
    }
    try {
      final gate = await checkMockPrerequisites();
      if (gate != StartGate.ready) return;
      final r = await svc.startStatic(fix, intervalSec: intervalSec.value);
      if (r is Err<void>) error.value = r.code == null ? r.message : '${mockErrorText(r.code)}${r.message.isEmpty ? '' : '\n${r.message}'}';
    } catch (e) {
      Logger.logs('startStatic: $e');
      error.value = 'Could not start the mock location. Try again.';
    }
  }

  Future<void> apply() async {
    final fix = draftFix;
    if (fix == null) return;
    final r = await svc.updateStatic(fix);
    if (r is Err<void>) {
      error.value = r.message;
    } else {
      DfFeedback.toast('Mock location updated');
    }
  }

  Future<void> stop() async {
    try {
      await svc.stop();
    } catch (e) {
      Logger.logs('stop: $e');
      DfFeedback.toast('Stop reported an error: $e', error: true);
    }
  }

  Future<void> pauseFeed(int seconds) async {
    try {
      await svc.pauseFeed(seconds);
    } catch (e) {
      DfFeedback.toast('Could not pause the mock feed', error: true);
    }
  }

  Future<void> showActual() async {
    final src = Get.find<ActualLocationSource>();
    final st = await src.request();
    actualStatus.value = st;
    if (st != ActualLocStatus.ready) return;
    try {
      actual.value = await src.current();
    } on TimeoutException {
      actualStatus.value = ActualLocStatus.error;
    } catch (e) {
      Logger.logs('current location: $e');
      actualStatus.value = ActualLocStatus.error;
    }
  }

  Future<void> savePlace(String label) async {
    final p = draft.value;
    if (p == null) return;
    await repo.savePlace(label: label, point: p, accuracyM: accuracyM.value, altitudeM: altitudeM.value);
    DfFeedback.toast('Place saved');
  }
}

class LocationHomeBinding implements Bindings {
  @override
  void dependencies() {
    Get.put(LocationHomeController());
  }
}

class LocationHomeView extends GetView<LocationHomeController> {
  const LocationHomeView({super.key});

  @override
  Widget build(BuildContext context) {
    final c = controller;
    return Obx(() {
      final mode = c.mode.value;
      return DfPage(
        title: 'Location Lab',
        toolId: 'loc.home',
        bottom: _bottom(context),
        body: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SegmentedButton<LocMode>(
              segments: const [
                ButtonSegment(value: LocMode.static, label: Text('Static')),
                ButtonSegment(value: LocMode.route, label: Text('Route')),
                ButtonSegment(value: LocMode.geofence, label: Text('Geofence')),
              ],
              selected: {mode},
              showSelectedIcon: false,
              onSelectionChanged: (s) => c.setMode(s.first),
            ),
            const SizedBox(height: 12),
            const MockCapabilityBanner(),
            _map(context, mode),
            const SizedBox(height: 12),
            if (c.svc.isActive && !c.svc.isInterrupted && (mode == LocMode.static || c.svc.isRoute)) ...[
              LiveSessionCard(configuredIntervalSec: c.svc.isStatic ? c.intervalSec.value : null),
              const SizedBox(height: 12),
            ],
            switch (mode) {
              LocMode.static => _staticCard(context),
              LocMode.route => _routeCard(context),
              LocMode.geofence => _geofenceCard(context),
            },
            if (c.error.value != null) ...[const SizedBox(height: 12), DfBanner(c.error.value!, tone: DfTone.error)],
            if (c.actualStatus.value != null && c.actualStatus.value != ActualLocStatus.ready) ...[
              const SizedBox(height: 12),
              DfBanner(
                c.actualStatus.value!.message,
                tone: DfTone.warning,
                action: c.actualStatus.value == ActualLocStatus.serviceOff ? 'Open location settings' : (c.actualStatus.value == ActualLocStatus.deniedForever ? 'Open app settings' : null),
                onAction: () => c.actualStatus.value == ActualLocStatus.serviceOff ? Get.find<ActualLocationSource>().openLocationSettings() : Get.find<ActualLocationSource>().openAppSettings(),
              ),
            ],
            if (c.actual.value?.isMocked == true) ...[
              const SizedBox(height: 12),
              const DfBanner('The device location shown is marked as a mock fix by Android (it comes from a mock provider), so it is not your physical location.', tone: DfTone.info),
            ],
            const SizedBox(height: 16),
            DfListGroup(children: [
              DfTile(title: 'Saved places & routes', subtitle: 'Import, export and record', icon: Icons.bookmarks_rounded, module: 'LOC', onTap: () => Get.toNamed(PageNames.locSaved)),
              DfTile(title: 'Mock location setup', subtitle: 'Developer options and prerequisites', icon: Icons.settings_suggest_rounded, module: 'LOC', onTap: () => Get.toNamed(PageNames.locSetup)),
            ]),
            if (c.svc.capability.value?.status == CapabilityStatus.notSupported) ...[
              const SizedBox(height: 12),
              const DfBanner('This platform supports route preview, geofence math, saved places and GPX/KML export, not system-wide mock GPS.', tone: DfTone.warning),
            ],
          ],
        ),
      );
    });
  }

  Widget _map(BuildContext context, LocMode mode) {
    final c = controller;
    final e = c.svc.event.value;
    final markers = <LocMarker>[
      if (mode == LocMode.static && c.draft.value != null) LocMarker(c.draft.value!, MarkerRole.selected, accuracyM: c.accuracyM.value),
      if (c.svc.isActive && e.position != null) LocMarker(GeoPoint(e.position!.lat, e.position!.lon), MarkerRole.live),
      if (c.actual.value != null) LocMarker(c.actual.value!.point, MarkerRole.actual, accuracyM: c.actual.value!.accuracyM),
    ];
    final routePts = mode == LocMode.route ? c.prefs.routePoints.map((p) => GeoPoint(p.lat, p.lon)).toList() : const <GeoPoint>[];
    final fences = mode == LocMode.geofence ? c.repo.geofences.map((g) => g.shape).toList() : const [];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        LocMap(
          markers: markers,
          route: routePts,
          fences: [...fences],
          fitKey: '${mode.name}${c.draft.value}${routePts.length}${c.actual.value?.point}',
          onTap: mode == LocMode.static ? (p) => c.setDraft(p) : null,
        ),
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(onPressed: c.showActual, icon: const Icon(Icons.my_location_rounded), label: const Text('Show my actual location')),
        ),
      ],
    );
  }

  Widget _staticCard(BuildContext context) {
    final c = controller;
    final running = c.svc.isStatic;
    return DfCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Wrap(spacing: 8, runSpacing: 4, crossAxisAlignment: WrapCrossAlignment.center, children: [
            Text('Selected location', style: context.tt.titleMedium?.copyWith(fontWeight: FontWeight.w700)),
            LocStatusChip(running ? (c.draftDiffers ? 'Draft: Apply to publish' : 'Publishing') : 'Draft', tone: running ? DfTone.info : DfTone.neutral),
          ]),
          const SizedBox(height: 12),
          CoordinateLine(point: c.draft.value, caption: running ? 'Map taps edit this draft until you Apply' : 'Selected mock position'),
          const SizedBox(height: 8),
          TextField(
            key: const Key('loc.coords'),
            controller: c.coordText,
            onSubmitted: c.applyTyped,
            onChanged: (_) => c.coordErr.value = null,
            textInputAction: TextInputAction.done,
            decoration: InputDecoration(
              labelText: 'Type or paste coordinates',
              hintText: 'latitude, longitude',
              errorText: c.coordErr.value,
              errorMaxLines: 3,
              suffixIcon: Row(mainAxisSize: MainAxisSize.min, children: [
                IconButton(tooltip: 'Paste coordinates', icon: const Icon(Icons.content_paste_rounded), onPressed: c.pasteCoordinates),
                IconButton(key: const Key('loc.coords.apply'), tooltip: 'Use these coordinates', icon: const Icon(Icons.check_rounded), onPressed: () => c.applyTyped(c.coordText.text)),
              ]),
            ),
          ),
          const SizedBox(height: 12),
          LayoutBuilder(builder: (context, cons) {
            final w = cons.maxWidth >= 300 ? (cons.maxWidth - 8) / 2 : cons.maxWidth;
            return Wrap(spacing: 8, runSpacing: 8, children: [
              SizedBox(width: w, child: DfStatTile(label: 'Accuracy', value: c.accuracyM.value.toStringAsFixed(0), unit: 'm', onTap: c.openPicker)),
              SizedBox(width: w, child: DfStatTile(label: 'Interval', value: '${c.intervalSec.value}', unit: 'sec', onTap: running ? null : c.openPicker)),
            ]);
          }),
          const SizedBox(height: 12),
          OutlinedButton.icon(onPressed: c.openPicker, icon: const Icon(Icons.edit_location_alt_outlined), label: const Text('Adjust location')),
          const SizedBox(height: 4),
          Wrap(spacing: 8, children: [
            TextButton.icon(
              onPressed: c.draft.value == null
                  ? null
                  : () async {
                      final name = await askText(context, title: 'Save place', label: 'Place name');
                      if (name != null) await c.savePlace(name);
                    },
              icon: const Icon(Icons.bookmark_add_outlined),
              label: const Text('Save place'),
            ),
            if (running)
              TextButton.icon(
                onPressed: () async {
                  final s = await pickFeedPause(context);
                  if (s != null) await c.pauseFeed(s);
                },
                icon: const Icon(Icons.signal_cellular_connected_no_internet_0_bar_rounded),
                label: const Text('Pause mock feed'),
              ),
          ]),
          if (running) Text('The update interval is fixed for a running session; stop and start again to change it.', style: context.tt.bodySmall),
        ],
      ),
    );
  }

  Widget _routeCard(BuildContext context) {
    final c = controller;
    final pts = c.prefs.routePoints;
    final s = c.prefs.routeSettings;
    RoutePlan? plan;
    try {
      plan = pts.length >= 2 ? RoutePlan.build(pts, loop: s.loop) : null;
    } catch (_) {}
    return DfCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text('Route configuration', style: context.tt.titleMedium?.copyWith(fontWeight: FontWeight.w700)),
          const SizedBox(height: 8),
          if (plan == null)
            Text('No route yet. Add a start, destination and optional waypoints, or import a GPX/KML file.', style: context.tt.bodyMedium)
          else
            LayoutBuilder(builder: (context, cons) {
              final w = cons.maxWidth >= 300 ? (cons.maxWidth - 8) / 2 : cons.maxWidth;
              return Wrap(spacing: 8, runSpacing: 8, children: [
                SizedBox(width: w, child: DfStatTile(label: 'Distance', value: formatDistance(plan!.totalM), caption: c.prefs.routeSource.label)),
                SizedBox(width: w, child: DfStatTile(label: 'Speed', value: s.speedKmh.toStringAsFixed(0), unit: 'km/h', caption: formatSimDuration(plan.duration(s.speedKmh)))),
              ]);
            }),
          const SizedBox(height: 12),
          OutlinedButton.icon(onPressed: () => Get.toNamed(PageNames.locRoute), icon: const Icon(Icons.route_rounded), label: Text(plan == null ? 'Build route' : 'Open route')),
        ],
      ),
    );
  }

  Widget _geofenceCard(BuildContext context) {
    final c = controller;
    final n = c.repo.geofences.length;
    return DfCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text('Geofence boundary', style: context.tt.titleMedium?.copyWith(fontWeight: FontWeight.w700)),
          const SizedBox(height: 8),
          Text(n == 0 ? 'No saved geofences. Draw a circle or polygon and test distances and transitions.' : '$n saved geofence${n == 1 ? '' : 's'}.', style: context.tt.bodyMedium),
          const SizedBox(height: 4),
          Text('Transitions are calculated by DevFriend; they are not another app\'s geofence callbacks.', style: context.tt.bodySmall),
          const SizedBox(height: 12),
          OutlinedButton.icon(onPressed: () => Get.toNamed(PageNames.locGeofence), icon: const Icon(Icons.radar_rounded), label: const Text('Open geofence tester')),
        ],
      ),
    );
  }

  Widget _bottom(BuildContext context) {
    final c = controller;
    final svc = c.svc;
    final busy = svc.busy.value;
    final notSupported = svc.capability.value?.status == CapabilityStatus.notSupported;
    if (svc.isActive && !svc.isInterrupted) {
      return DfPrimaryBar(children: [
        if (svc.isStatic && c.mode.value == LocMode.static)
          OutlinedButton(onPressed: busy || !c.draftDiffers ? null : c.apply, child: const Text('Apply'))
        else
          OutlinedButton(onPressed: () => Get.toNamed(svc.isStatic ? PageNames.location : PageNames.locRoute), child: Text(svc.isStatic ? 'Static session' : 'Manage route')),
        FilledButton.icon(
          style: FilledButton.styleFrom(backgroundColor: context.df.error, foregroundColor: context.cs.onError),
          onPressed: busy ? null : c.stop,
          icon: const Icon(Icons.stop_rounded),
          label: const Text('Stop'),
        ),
      ]);
    }
    return DfPrimaryBar(children: [
      switch (c.mode.value) {
        LocMode.static => FilledButton.icon(
            onPressed: busy || notSupported || c.draft.value == null ? null : c.start,
            icon: const Icon(Icons.play_arrow_rounded),
            label: Text(notSupported ? 'Mock GPS not supported' : 'Start mock location'),
          ),
        LocMode.route => FilledButton.icon(onPressed: () => Get.toNamed(PageNames.locRoute), icon: const Icon(Icons.route_rounded), label: const Text('Open route builder')),
        LocMode.geofence => FilledButton.icon(onPressed: () => Get.toNamed(PageNames.locGeofence), icon: const Icon(Icons.radar_rounded), label: const Text('Open geofence tester')),
      },
    ]);
  }
}
