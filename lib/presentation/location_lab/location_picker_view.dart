import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:get/get.dart';

import '../../app/utils/custom_functions/logger.dart';
import '../../app/config/tokens.dart';
import '../../app/utils/custom_widgets/df_components.dart';
import '../../app/utils/custom_widgets/df_io.dart';
import '../../app/utils/custom_widgets/df_page.dart';
import '../../data/repositories/location_lab/location_models.dart';
import '../../data/repositories/location_lab/location_repository.dart';
import '../../domain/location_lab/geo.dart';
import '../../data/services/location_lab/actual_location.dart';
import 'widgets/loc_map.dart';
import 'widgets/loc_widgets.dart';

/// LOC-S02: choose a location by map tap, typed/pasted coordinates (decimal or DMS), saved place or the
/// actual device location. Returns a map `{lat, lon, accuracyM, intervalSec, altitudeM, bearingDeg}`.
class LocationPickerController extends GetxController {
  final repo = LocationRepository.to;

  final lat = TextEditingController();
  final lon = TextEditingController();
  final query = TextEditingController();
  final altitude = TextEditingController();
  final bearing = TextEditingController();

  final point = Rxn<GeoPoint>();
  final latErr = RxnString();
  final lonErr = RxnString();
  final queryErr = RxnString();
  final altErr = RxnString();
  final bearingErr = RxnString();
  final accuracyM = 10.0.obs;
  final intervalSec = 1.0.obs;
  final q = ''.obs;
  final actualStatus = Rxn<ActualLocStatus>();
  final actual = Rxn<ActualFix>();
  final locating = false.obs;

  String title = 'Choose location';
  bool pointOnly = false;

  @override
  void onInit() {
    super.onInit();
    final a = Get.arguments;
    if (a is Map) {
      title = a['title'] as String? ?? title;
      pointOnly = a['pointOnly'] == true;
      final la = a['lat'], lo = a['lon'];
      if (la is double && lo is double) _setPoint(GeoPoint(la, lo));
      if (a['accuracyM'] is double) accuracyM.value = (a['accuracyM'] as double).clamp(1, 1000);
      if (a['intervalSec'] is int) intervalSec.value = (a['intervalSec'] as int).clamp(1, 60).toDouble();
      if (a['altitudeM'] is double) altitude.text = '${a['altitudeM']}';
      if (a['bearingDeg'] is double) bearing.text = '${a['bearingDeg']}';
    }
    repo.ensureLoaded();
  }

  @override
  void onClose() {
    for (final c in [lat, lon, query, altitude, bearing]) {
      c.dispose();
    }
    super.onClose();
  }

  void _setPoint(GeoPoint p) {
    point.value = p;
    lat.text = p.lat.toString();
    lon.text = p.lon.toString();
    latErr.value = null;
    lonErr.value = null;
  }

  void onMapTap(GeoPoint p) => _setPoint(GeoPoint(double.parse(p.lat.toStringAsFixed(7)), double.parse(p.lon.toStringAsFixed(7))));

  void onFieldsChanged() {
    latErr.value = lat.text.isEmpty ? null : CoordinateParser.latError(lat.text);
    lonErr.value = lon.text.isEmpty ? null : CoordinateParser.lonError(lon.text);
    final r = CoordinateParser.fromFields(lat.text, lon.text);
    point.value = r.point;
  }

  /// Paste/search box: coordinates are parsed; anything else filters saved places.
  void onQuery(String s) {
    q.value = s.trim();
    queryErr.value = null;
    if (s.trim().isEmpty) return;
    final looksLikeCoords = RegExp(r'^[\s\d+\-.,;°º˚′’"″”NSEWnsew()\[\]]+$').hasMatch(s) && RegExp(r'\d').hasMatch(s);
    if (!looksLikeCoords) return;
    final r = CoordinateParser.parse(s);
    if (r.isOk) {
      _setPoint(r.point!);
    } else {
      queryErr.value = r.error;
    }
  }

  Future<void> pasteCoordinates() async {
    final d = await Clipboard.getData(Clipboard.kTextPlain);
    final t = d?.text?.trim() ?? '';
    query.text = t;
    onQuery(t);
  }

  List<SavedPlace> get matches {
    final s = q.value.toLowerCase();
    final all = repo.places.toList();
    if (s.isEmpty) return all.take(8).toList();
    return all.where((p) => p.label.toLowerCase().contains(s)).take(8).toList();
  }

  void usePlace(SavedPlace p) {
    _setPoint(p.point);
    if (p.accuracyM != null) accuracyM.value = p.accuracyM!.clamp(1, 1000);
  }

  Future<void> useActual() async {
    final src = Get.find<ActualLocationSource>();
    locating.value = true;
    try {
      final st = await src.request();
      actualStatus.value = st;
      if (st != ActualLocStatus.ready) return;
      final f = await src.current();
      if (f == null) return;
      actual.value = f;
      _setPoint(f.point);
      if (f.isMocked) DfFeedback.toast('Note: this reading is marked as a mock location by Android');
    } on TimeoutException {
      actualStatus.value = ActualLocStatus.error;
    } catch (e) {
      Logger.logs('picker actual location: $e');
      actualStatus.value = ActualLocStatus.error;
    } finally {
      locating.value = false;
    }
  }

  double? _optional(TextEditingController c, RxnString err, {double? min, double? max, required String what}) {
    final t = c.text.trim();
    err.value = null;
    if (t.isEmpty) return null;
    final v = CoordinateParser.parseDecimal(t);
    if (v == null || (min != null && v < min) || (max != null && v > max)) {
      err.value = min == null ? 'Enter a number' : '$what must be $min-$max';
      return double.nan;
    }
    return v;
  }

  void confirm() {
    onFieldsChanged();
    final p = point.value;
    if (p == null) {
      latErr.value ??= CoordinateParser.latError(lat.text);
      lonErr.value ??= CoordinateParser.lonError(lon.text);
      return;
    }
    final alt = pointOnly ? null : _optional(altitude, altErr, what: 'Altitude');
    final brg = pointOnly ? null : _optional(bearing, bearingErr, min: 0, max: 360, what: 'Bearing');
    if ((alt?.isNaN ?? false) || (brg?.isNaN ?? false)) return;
    Get.back(result: {
      'lat': p.lat,
      'lon': p.lon,
      'accuracyM': accuracyM.value,
      'intervalSec': intervalSec.value.round(),
      'altitudeM': alt,
      'bearingDeg': brg,
    });
  }
}

class LocationPickerBinding implements Bindings {
  @override
  void dependencies() {
    Get.put(LocationPickerController());
  }
}

class LocationPickerView extends GetView<LocationPickerController> {
  const LocationPickerView({super.key});

  @override
  Widget build(BuildContext context) {
    final c = controller;
    return DfPage(
      title: c.title,
      subtitle: 'Location Lab',
      bottom: Obx(() => DfPrimaryBar(children: [
            FilledButton.icon(onPressed: c.point.value == null ? null : c.confirm, icon: const Icon(Icons.check_rounded), label: const Text('Use location')),
          ])),
      body: Obx(() => Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              TextField(
                controller: c.query,
                onChanged: c.onQuery,
                decoration: InputDecoration(
                  prefixIcon: const Icon(Icons.search_rounded),
                  hintText: 'Paste "lat, lon" or search saved places',
                  errorText: c.queryErr.value,
                  errorMaxLines: 2,
                  suffixIcon: IconButton(tooltip: 'Paste coordinates', icon: const Icon(Icons.content_paste_rounded), onPressed: c.pasteCoordinates),
                ),
              ),
              const SizedBox(height: 4),
              Text('Address search needs a configured geocoding provider; none is configured, so search covers coordinates and saved places only.', style: context.tt.bodySmall),
              const SizedBox(height: 12),
              LocMap(
                markers: [
                  if (c.point.value != null) LocMarker(c.point.value!, MarkerRole.selected, accuracyM: c.pointOnly ? null : c.accuracyM.value),
                  if (c.actual.value != null && c.actual.value!.point != c.point.value) LocMarker(c.actual.value!.point, MarkerRole.actual, accuracyM: c.actual.value!.accuracyM),
                ],
                onTap: c.onMapTap,
                fitKey: c.point.value == null ? 'none' : 'p',
              ),
              const SizedBox(height: 12),
              DfCard(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text('Coordinates', style: context.tt.titleMedium?.copyWith(fontWeight: FontWeight.w700)),
                    const SizedBox(height: 8),
                    TextField(
                      key: const Key('loc.lat'),
                      controller: c.lat,
                      onChanged: (_) => c.onFieldsChanged(),
                      keyboardType: const TextInputType.numberWithOptions(decimal: true, signed: true),
                      decoration: InputDecoration(labelText: 'Latitude (-90 to 90)', errorText: c.latErr.value),
                    ),
                    const SizedBox(height: 8),
                    TextField(
                      key: const Key('loc.lon'),
                      controller: c.lon,
                      onChanged: (_) => c.onFieldsChanged(),
                      keyboardType: const TextInputType.numberWithOptions(decimal: true, signed: true),
                      decoration: InputDecoration(labelText: 'Longitude (-180 to 180)', errorText: c.lonErr.value),
                    ),
                    if (c.point.value != null) ...[
                      const SizedBox(height: 8),
                      Text('DMS: ${CoordinateParser.formatDms(c.point.value!)}', style: context.tt.bodySmall),
                    ],
                    if (!c.pointOnly) ...[
                      const SizedBox(height: 16),
                      DfSliderField(label: 'Horizontal accuracy', value: c.accuracyM.value, min: 1, max: 1000, unit: 'm', onChanged: (v) => c.accuracyM.value = v),
                      DfSliderField(label: 'Update interval', value: c.intervalSec.value, min: 1, max: 60, divisions: 59, unit: 's', onChanged: (v) => c.intervalSec.value = v),
                      TextField(
                        controller: c.altitude,
                        keyboardType: const TextInputType.numberWithOptions(decimal: true, signed: true),
                        decoration: InputDecoration(labelText: 'Altitude (optional)', suffixText: 'm', errorText: c.altErr.value),
                      ),
                      const SizedBox(height: 8),
                      TextField(
                        controller: c.bearing,
                        keyboardType: const TextInputType.numberWithOptions(decimal: true),
                        decoration: InputDecoration(labelText: 'Bearing (optional, 0-360)', suffixText: '°', errorText: c.bearingErr.value),
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(height: 12),
              DfListGroup(children: [
                DfTile(
                  title: c.locating.value ? 'Reading actual location…' : 'Use actual location',
                  subtitle: 'Asks for location permission when needed',
                  icon: Icons.my_location_rounded,
                  module: 'LOC',
                  onTap: c.locating.value ? null : c.useActual,
                ),
                if (c.point.value != null)
                  DfTile(
                    title: 'Copy coordinates',
                    subtitle: CoordinateParser.format(c.point.value!),
                    icon: Icons.copy_rounded,
                    module: 'LOC',
                    onTap: () => DfFeedback.copy(CoordinateParser.format(c.point.value!), what: 'Coordinates'),
                  ),
                if (c.point.value != null)
                  DfTile(
                    title: 'Save this place',
                    subtitle: 'Name the selected coordinates',
                    icon: Icons.bookmark_add_outlined,
                    module: 'LOC',
                    onTap: () async {
                      final name = await askText(context, title: 'Save place', label: 'Place name');
                      if (name == null) return;
                      await c.repo.savePlace(label: name, point: c.point.value!, accuracyM: c.pointOnly ? null : c.accuracyM.value);
                      DfFeedback.toast('Place saved');
                    },
                  ),
              ]),
              if (c.actualStatus.value != null && c.actualStatus.value != ActualLocStatus.ready) ...[
                const SizedBox(height: 12),
                DfBanner(c.actualStatus.value!.message, tone: DfTone.warning, action: 'Open settings', onAction: () {
                  final src = Get.find<ActualLocationSource>();
                  c.actualStatus.value == ActualLocStatus.serviceOff ? src.openLocationSettings() : src.openAppSettings();
                }),
              ],
              const DfSectionHeader('Saved places'),
              if (c.matches.isEmpty)
                Text(c.q.value.isEmpty ? 'No saved places yet.' : 'No saved place matches "${c.q.value}".', style: context.tt.bodyMedium)
              else
                DfListGroup(children: [
                  for (final p in c.matches)
                    DfTile(
                      title: p.label,
                      subtitle: CoordinateParser.format(p.point, precision: 5),
                      icon: p.favorite ? Icons.star_rounded : Icons.place_outlined,
                      module: 'LOC',
                      onTap: () => c.usePlace(p),
                    ),
                ]),
              SizedBox(height: DfTokens.s16),
            ],
          )),
    );
  }
}
