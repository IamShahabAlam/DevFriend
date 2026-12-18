import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:get/get.dart';
import 'package:latlong2/latlong.dart' hide Path;

import '../../../app/service/service_handler/settings_store.dart';
import '../../../app/config/tokens.dart';
import '../../../app/utils/custom_widgets/df_components.dart';
import '../../../app/utils/custom_widgets/df_io.dart';
import '../../../app/utils/custom_widgets/df_local.dart';
import '../../../domain/location_lab/geo.dart';
import '../../../domain/location_lab/geofence.dart';
import '../../../domain/location_lab/tile_config.dart';

/// What a marker represents. Actual, selected-mock and simulated positions are always visually distinct
/// and labelled (spec §7.2), never by colour alone.
enum MarkerRole {
  selected('Selected mock', 'M'),
  live('Simulated position', 'S'),
  actual('Your actual location', 'A'),
  waypoint('Waypoint', ''),
  test('Test point', 'T');

  const MarkerRole(this.legend, this.letter);
  final String legend;
  final String letter;
}

class LocMarker {
  const LocMarker(this.point, this.role, {this.label, this.accuracyM});
  final GeoPoint point;
  final MarkerRole role;
  final String? label;
  final double? accuracyM;
}

/// Map with a user-configured tile provider, or an offline coordinate view when none is set
/// (DevFriend never ships a default tile server).
class LocMap extends StatelessWidget {
  const LocMap({
    super.key,
    this.markers = const [],
    this.route = const [],
    this.fences = const [],
    this.drift = const [],
    this.onTap,
    this.height = 230,
    this.fitKey,
  });

  final List<LocMarker> markers;
  final List<GeoPoint> route;
  final List<GeofenceShape> fences;
  final List<GeoPoint> drift;
  final ValueChanged<GeoPoint>? onTap;
  final double height;

  /// Changing this key re-frames the map on the content.
  final Object? fitKey;

  List<GeoPoint> get _all => [
        ...markers.map((m) => m.point),
        ...route,
        for (final f in fences) ...f.outline,
        ...drift,
      ];

  @override
  Widget build(BuildContext context) {
    final settings = SettingsStore.to;
    return Obx(() {
      final url = settings.mapTileUrl.value.trim();
      final attribution = settings.mapAttribution.value.trim();
      final online = url.isNotEmpty && TileConfig.validateTemplate(url) == null && attribution.isNotEmpty;
      final roles = {for (final m in markers) m.role};
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(DfTokens.rLarge),
            child: SizedBox(
              height: height,
              child: online ? _online(context, url, attribution) : _offline(context),
            ),
          ),
          if (roles.isNotEmpty || route.isNotEmpty || fences.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Wrap(spacing: 12, runSpacing: 4, children: [
                for (final r in MarkerRole.values)
                  if (roles.contains(r) && r != MarkerRole.waypoint) _LegendItem(role: r),
                if (route.isNotEmpty) _LegendLine(label: 'Route (straight segments)', color: context.df.module('LOC').fg),
                if (fences.isNotEmpty) _LegendLine(label: 'Geofence boundary', color: context.df.warning, dashed: true),
              ]),
            ),
        ],
      );
    });
  }

  Widget _offline(BuildContext context) {
    final pts = _all;
    return Stack(
      children: [
        Positioned.fill(
          child: Semantics(
            label: pts.isEmpty
                ? 'Offline coordinate view. No coordinates yet.'
                : 'Offline coordinate view with ${markers.length} markers${route.isEmpty ? '' : ' and a route of ${route.length} points'}.${onTap == null ? '' : ' Tap to choose a location.'}',
            child: _OfflineCanvas(markers: markers, route: route, fences: fences, drift: drift, onTap: onTap),
          ),
        ),
        Positioned(
          left: 8,
          bottom: 8,
          right: 8,
          child: Wrap(
            spacing: 8,
            runSpacing: 4,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                decoration: BoxDecoration(color: context.df.surface.withValues(alpha: 0.92), borderRadius: BorderRadius.circular(DfTokens.rSmall)),
                child: Text('Offline view · no map tiles', style: context.tt.labelSmall),
              ),
              Material(
                color: context.df.surface.withValues(alpha: 0.92),
                borderRadius: BorderRadius.circular(DfTokens.rSmall),
                child: InkWell(
                  borderRadius: BorderRadius.circular(DfTokens.rSmall),
                  onTap: () => TileProviderSheet.show(context),
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(minHeight: 32),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                      child: Text('Configure map tiles', style: context.tt.labelSmall?.copyWith(color: context.cs.primary, fontWeight: FontWeight.w700)),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _online(BuildContext context, String url, String attribution) {
    final pts = _all;
    final loc = context.df.module('LOC');
    LatLng ll(GeoPoint p) => LatLng(p.lat, p.lon);
    MapOptions options;
    if (pts.length >= 2) {
      options = MapOptions(
        initialCameraFit: CameraFit.coordinates(coordinates: pts.map(ll).toList(), padding: const EdgeInsets.all(36), maxZoom: 17),
        onTap: onTap == null ? null : (_, p) => onTap!(GeoPoint(p.latitude, Geo.normalizeLon(p.longitude))),
      );
    } else {
      options = MapOptions(
        initialCenter: pts.isEmpty ? const LatLng(0, 0) : ll(pts.first),
        initialZoom: pts.isEmpty ? 2 : 15,
        onTap: onTap == null ? null : (_, p) => onTap!(GeoPoint(p.latitude, Geo.normalizeLon(p.longitude))),
      );
    }
    return FlutterMap(
      key: ValueKey(fitKey),
      options: options,
      children: [
        TileLayer(
          urlTemplate: url,
          // `{s}` is the conventional a/b/c subdomain placeholder; flutter_map needs the list explicitly.
          subdomains: url.contains('{s}') ? const ['a', 'b', 'c'] : const [],
          userAgentPackageName: 'com.devcatstudios.devfriend',
          maxNativeZoom: 19,
        ),
        if (fences.isNotEmpty)
          PolylineLayer(polylines: [
            for (final f in fences) Polyline(points: f.outline.map(ll).toList(), color: context.df.warning, strokeWidth: 3, pattern: StrokePattern.dashed(segments: const [8, 6])),
          ]),
        if (route.length >= 2) PolylineLayer(polylines: [Polyline(points: route.map(ll).toList(), color: loc.fg, strokeWidth: 4)]),
        CircleLayer(circles: [
          for (final m in markers)
            if (m.accuracyM != null && m.accuracyM! > 0)
              CircleMarker(point: ll(m.point), radius: m.accuracyM!, useRadiusInMeter: true, color: _roleColor(context, m.role).withValues(alpha: 0.12), borderColor: _roleColor(context, m.role), borderStrokeWidth: 1),
          for (final d in drift) CircleMarker(point: ll(d), radius: 3, color: loc.fg.withValues(alpha: 0.5)),
        ]),
        MarkerLayer(markers: [
          for (final m in markers) Marker(point: ll(m.point), width: 34, height: 34, child: _MarkerGlyph(marker: m)),
        ]),
        SimpleAttributionWidget(source: Text(attribution, style: context.tt.labelSmall)),
      ],
    );
  }
}

Color _roleColor(BuildContext context, MarkerRole r) => switch (r) {
      MarkerRole.selected => context.cs.primary,
      MarkerRole.live => context.df.module('LOC').fg,
      MarkerRole.actual => context.df.module('DEV').fg,
      MarkerRole.waypoint => context.df.module('LOC').fg,
      MarkerRole.test => context.df.warning,
    };

/// Marker glyph: shape + letter, so meaning never depends on colour.
class _MarkerGlyph extends StatelessWidget {
  const _MarkerGlyph({required this.marker});
  final LocMarker marker;

  @override
  Widget build(BuildContext context) {
    final c = _roleColor(context, marker.role);
    final text = marker.label ?? marker.role.letter;
    final shape = switch (marker.role) {
      MarkerRole.actual => BoxShape.rectangle,
      _ => BoxShape.circle,
    };
    return Semantics(
      label: '${marker.role.legend}${marker.label == null ? '' : ' ${marker.label}'}',
      child: Center(
        child: Container(
          width: 26,
          height: 26,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: marker.role == MarkerRole.live ? c : context.df.surface,
            shape: shape,
            borderRadius: shape == BoxShape.rectangle ? BorderRadius.circular(6) : null,
            border: Border.all(color: c, width: 3),
          ),
          child: Text(text,
              style: TextStyle(fontSize: 11, fontWeight: FontWeight.w800, color: marker.role == MarkerRole.live ? context.df.surface : c), textScaler: TextScaler.noScaling),
        ),
      ),
    );
  }
}

class _LegendItem extends StatelessWidget {
  const _LegendItem({required this.role});
  final MarkerRole role;

  @override
  Widget build(BuildContext context) => Row(mainAxisSize: MainAxisSize.min, children: [
        SizedBox(width: 22, height: 22, child: _MarkerGlyph(marker: LocMarker(const GeoPoint(0, 0), role))),
        const SizedBox(width: 4),
        Flexible(child: Text(role.legend, style: context.tt.bodySmall)),
      ]);
}

class _LegendLine extends StatelessWidget {
  const _LegendLine({required this.label, required this.color, this.dashed = false});
  final String label;
  final Color color;
  final bool dashed;

  @override
  Widget build(BuildContext context) => Row(mainAxisSize: MainAxisSize.min, children: [
        Container(width: 18, height: 3, color: color, margin: const EdgeInsets.only(right: 4)),
        Flexible(child: Text(label, style: context.tt.bodySmall)),
      ]);
}

/// Simple equirectangular preview that works with no basemap.
class _OfflineCanvas extends StatelessWidget {
  const _OfflineCanvas({required this.markers, required this.route, required this.fences, required this.drift, this.onTap});
  final List<LocMarker> markers;
  final List<GeoPoint> route;
  final List<GeofenceShape> fences;
  final List<GeoPoint> drift;
  final ValueChanged<GeoPoint>? onTap;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(builder: (context, c) {
      final size = Size(c.maxWidth, c.maxHeight);
      final proj = _Projection.fit(
        [...markers.map((m) => m.point), ...route, for (final f in fences) ...f.outline, ...drift],
        size,
      );
      return GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapUp: onTap == null || proj == null
            ? null
            : (d) {
                final p = proj.unproject(d.localPosition);
                if (p.isValid) onTap!(p);
              },
        child: Stack(children: [
          Positioned.fill(
            child: CustomPaint(
              painter: _OfflinePainter(
                proj: proj,
                route: route,
                fences: fences,
                drift: drift,
                grid: context.df.border,
                gridText: context.df.textMuted,
                bg: context.df.surfaceMuted,
                routeColor: context.df.module('LOC').fg,
                fenceColor: context.df.warning,
                markers: markers,
                markerColor: (r) => _roleColor(context, r),
              ),
            ),
          ),
          if (proj != null)
            for (final m in markers)
              Positioned(
                left: proj.project(m.point).dx - 17,
                top: proj.project(m.point).dy - 17,
                width: 34,
                height: 34,
                child: _MarkerGlyph(marker: m),
              ),
          if (proj == null)
            Center(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Text('No coordinates yet. Enter or paste a latitude and longitude.', textAlign: TextAlign.center, style: context.tt.bodySmall),
              ),
            ),
        ]),
      );
    });
  }
}

class _Projection {
  _Projection(this.centerLat, this.centerLon, this.scale, this.size, this.k);
  final double centerLat, centerLon, scale, k; // k = cos(centerLat)
  final Size size;

  static _Projection? fit(List<GeoPoint> pts, Size size) {
    if (pts.isEmpty || size.isEmpty) return null;
    // Unwrap longitudes around the first point so antimeridian-spanning content stays contiguous.
    final ref = pts.first.lon;
    double un(double lon) {
      var d = lon - ref;
      if (d > 180) d -= 360;
      if (d < -180) d += 360;
      return ref + d;
    }

    var minLat = 90.0, maxLat = -90.0, minLon = double.infinity, maxLon = -double.infinity;
    for (final p in pts) {
      minLat = math.min(minLat, p.lat);
      maxLat = math.max(maxLat, p.lat);
      minLon = math.min(minLon, un(p.lon));
      maxLon = math.max(maxLon, un(p.lon));
    }
    final cLat = (minLat + maxLat) / 2, cLon = (minLon + maxLon) / 2;
    final k = math.cos(Geo.rad(cLat)).abs().clamp(0.05, 1.0);
    final spanX = math.max((maxLon - minLon) * k, 0.004);
    final spanY = math.max(maxLat - minLat, 0.004);
    const pad = 40.0;
    final scale = math.min((size.width - 2 * pad) / spanX, (size.height - 2 * pad) / spanY);
    return _Projection(cLat, cLon, scale, size, k);
  }

  Offset project(GeoPoint p) {
    var d = p.lon - centerLon;
    if (d > 180) d -= 360;
    if (d < -180) d += 360;
    return Offset(size.width / 2 + d * k * scale, size.height / 2 - (p.lat - centerLat) * scale);
  }

  GeoPoint unproject(Offset o) {
    final lon = centerLon + (o.dx - size.width / 2) / (k * scale);
    final lat = centerLat - (o.dy - size.height / 2) / scale;
    return GeoPoint(lat.clamp(-90.0, 90.0), Geo.normalizeLon(lon));
  }
}

class _OfflinePainter extends CustomPainter {
  _OfflinePainter({
    required this.proj,
    required this.route,
    required this.fences,
    required this.drift,
    required this.grid,
    required this.gridText,
    required this.bg,
    required this.routeColor,
    required this.fenceColor,
    required this.markers,
    required this.markerColor,
  });

  final _Projection? proj;
  final List<GeoPoint> route;
  final List<GeofenceShape> fences;
  final List<GeoPoint> drift;
  final Color grid, gridText, bg, routeColor, fenceColor;
  final List<LocMarker> markers;
  final Color Function(MarkerRole) markerColor;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRect(Offset.zero & size, Paint()..color = bg);
    final p = proj;
    if (p == null) return;
    // Grid with coordinate labels.
    final gp = Paint()
      ..color = grid
      ..strokeWidth = 1;
    final tl = p.unproject(Offset.zero), br = p.unproject(Offset(size.width, size.height));
    final span = (tl.lat - br.lat).abs();
    final step = _niceStep(span / 4);
    for (var lat = (br.lat / step).floor() * step; lat <= tl.lat + step; lat += step) {
      final y = p.project(GeoPoint(lat, p.centerLon)).dy;
      canvas.drawLine(Offset(0, y), Offset(size.width, y), gp);
      _text(canvas, lat.toStringAsFixed(_dec(step)), Offset(4, y - 14));
    }
    final lonSpan = span / p.k * (size.width / size.height);
    final lstep = _niceStep(lonSpan / 4);
    final left = p.centerLon - (size.width / 2) / (p.k * p.scale);
    for (var lon = (left / lstep).floor() * lstep; lon <= left + lonSpan * 1.5 + lstep; lon += lstep) {
      final x = p.project(GeoPoint(p.centerLat, Geo.normalizeLon(lon))).dx;
      canvas.drawLine(Offset(x, 0), Offset(x, size.height), gp);
      _text(canvas, Geo.normalizeLon(lon).toStringAsFixed(_dec(lstep)), Offset(x + 3, 4));
    }
    // Fences.
    for (final f in fences) {
      final pts = f.outline.map(p.project).toList();
      final paint = Paint()
        ..color = fenceColor
        ..strokeWidth = 2.5
        ..style = PaintingStyle.stroke;
      canvas.drawPath(Path()..addPolygon(pts, false), paint);
      canvas.drawPath(Path()..addPolygon(pts, false), Paint()..color = fenceColor.withValues(alpha: 0.08));
    }
    // Route.
    if (route.length >= 2) {
      canvas.drawPath(
        Path()..addPolygon(route.map(p.project).toList(), false),
        Paint()
          ..color = routeColor
          ..strokeWidth = 3.5
          ..style = PaintingStyle.stroke
          ..strokeJoin = StrokeJoin.round,
      );
    }
    for (final d in drift) {
      canvas.drawCircle(p.project(d), 2.5, Paint()..color = routeColor.withValues(alpha: 0.6));
    }
    // Accuracy rings.
    for (final m in markers) {
      if (m.accuracyM == null || m.accuracyM! <= 0) continue;
      final r = m.accuracyM! / Geo.earthRadiusM * 180 / math.pi * p.scale;
      if (r < 2 || r > size.longestSide * 2) continue;
      final c = markerColor(m.role);
      canvas.drawCircle(p.project(m.point), r, Paint()..color = c.withValues(alpha: 0.10));
      canvas.drawCircle(
          p.project(m.point),
          r,
          Paint()
            ..color = c
            ..style = PaintingStyle.stroke);
    }
  }

  int _dec(double step) => step >= 1 ? 0 : (-math.log(step) / math.ln10).ceil().clamp(0, 6);

  double _niceStep(double raw) {
    if (raw <= 0 || !raw.isFinite) return 1;
    final mag = math.pow(10, (math.log(raw) / math.ln10).floor()).toDouble();
    final n = raw / mag;
    return (n < 2 ? 1 : n < 5 ? 2 : 5) * mag;
  }

  void _text(Canvas canvas, String s, Offset at) {
    final tp = TextPainter(text: TextSpan(text: s, style: TextStyle(color: gridText, fontSize: 9)), textDirection: TextDirection.ltr)..layout();
    tp.paint(canvas, at);
  }

  @override
  bool shouldRepaint(covariant _OfflinePainter old) => true;
}

/// Configure a user-chosen tile provider (URL template + attribution). Nothing is preconfigured.
class TileProviderSheet extends StatelessWidget {
  const TileProviderSheet({super.key});

  static Future<void> show(BuildContext context) => showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        showDragHandle: true,
        builder: (_) => const TileProviderSheet(),
      );

  Future<void> _save(BuildContext context, TileProviderSheetController c) async {
    if (!await c.save()) return;
    if (c.isClosed || !context.mounted) return;
    Navigator.of(context).pop();
    DfFeedback.toast('Map tile provider saved');
  }

  Future<void> _remove(BuildContext context, TileProviderSheetController c) async {
    await c.remove();
    if (c.isClosed || !context.mounted) return;
    Navigator.of(context).pop();
    DfFeedback.toast('Map tiles removed: offline coordinate view');
  }

  @override
  Widget build(BuildContext context) {
    return DfLocal<TileProviderSheetController>(
      create: TileProviderSheetController.new,
      builder: (c) {
        final configured = SettingsStore.to.mapTileUrl.value.isNotEmpty;
        return Padding(
          padding: EdgeInsets.fromLTRB(16, 0, 16, 16 + MediaQuery.viewInsetsOf(context).bottom),
          child: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text('Map tile provider', style: context.tt.titleLarge),
                const SizedBox(height: 8),
                const DfBanner(
                  'DevFriend does not include a map provider. Enter a tile service you are allowed to use and follow its usage policy '
                  '(rate limits, caching, API-key restrictions, attribution). Tile requests reveal the viewed area to that provider. '
                  'Without a provider, the offline coordinate view still supports every feature.',
                  tone: DfTone.info,
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: c.url,
                  keyboardType: TextInputType.url,
                  autocorrect: false,
                  decoration: InputDecoration(labelText: 'URL template', hintText: 'https://tiles.example/{z}/{x}/{y}.png', errorText: c.urlErr, errorMaxLines: 3),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: c.attr,
                  decoration: InputDecoration(labelText: 'Attribution (shown on the map)', errorText: c.attrErr, errorMaxLines: 3),
                ),
                if (TileConfig.isInsecure(c.url.text)) ...[
                  const SizedBox(height: 8),
                  const DfBanner('Plain http sends tile requests unencrypted.', tone: DfTone.warning),
                ],
                const SizedBox(height: 16),
                FilledButton(onPressed: () => _save(context, c), child: const Text('Save provider')),
                if (configured) TextButton(onPressed: () => _remove(context, c), child: const Text('Remove provider (offline view)')),
              ],
            ),
          ),
        );
      },
    );
  }
}

/// Local state of [TileProviderSheet]: the two fields and their validation errors.
class TileProviderSheetController extends GetxController {
  late final TextEditingController url;
  late final TextEditingController attr;
  String? urlErr, attrErr;

  @override
  void onInit() {
    super.onInit();
    url = TextEditingController(text: SettingsStore.to.mapTileUrl.value);
    attr = TextEditingController(text: SettingsStore.to.mapAttribution.value);
  }

  /// Validates and saves both fields; returns false (showing the errors) when either is invalid.
  Future<bool> save() async {
    urlErr = TileConfig.validateTemplate(url.text);
    attrErr = TileConfig.validateAttribution(attr.text);
    update();
    if (urlErr != null || attrErr != null) return false;
    await SettingsStore.to.mapTileUrl.save(url.text.trim());
    await SettingsStore.to.mapAttribution.save(attr.text.trim());
    return true;
  }

  Future<void> remove() async {
    await SettingsStore.to.mapTileUrl.save('');
    await SettingsStore.to.mapAttribution.save('');
  }

  @override
  void onClose() {
    url.dispose();
    attr.dispose();
    super.onClose();
  }
}
