import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../routes/app_pages.dart';
import '../../domain/platform/contracts/location_engine.dart';
import '../../app/utils/custom_functions/logger.dart';
import '../../app/config/tokens.dart';
import '../../app/utils/custom_widgets/df_components.dart';
import '../../app/utils/custom_widgets/df_io.dart';
import '../../app/utils/custom_widgets/df_page.dart';
import '../../data/repositories/location_lab/location_models.dart';
import '../../data/repositories/location_lab/location_prefs.dart';
import '../../data/repositories/location_lab/location_repository.dart';
import '../../domain/location_lab/geo.dart';
import '../../domain/location_lab/gpx_kml.dart';
import '../../domain/location_lab/route_math.dart';
import '../../data/services/location_lab/actual_location.dart';
import '../../data/services/location_lab/location_session.dart';
import 'widgets/loc_widgets.dart';

enum RecordState { idle, recording, review }

/// Parses a GPX/KML file in a separate isolate that can be killed (cancellation).
class GeoImportJob {
  Isolate? _iso;
  ReceivePort? _port;
  bool _cancelled = false;

  Future<GeoImport?> run(List<int> bytes) async {
    final port = ReceivePort();
    _port = port;
    final done = Completer<GeoImport?>();
    port.listen((msg) {
      if (done.isCompleted) return;
      if (msg is GeoImport) {
        done.complete(msg);
      } else if (msg is String) {
        done.completeError(GeoFileException(msg));
      } else {
        done.complete(null);
      }
      port.close();
    });
    _iso = await Isolate.spawn(_entry, (port.sendPort, bytes), onExit: port.sendPort);
    if (_cancelled) cancel();
    return done.future;
  }

  static void _entry((SendPort, List<int>) args) {
    final (send, bytes) = args;
    try {
      send.send(GeoFiles.parseBytes(bytes));
    } on GeoFileException catch (e) {
      send.send(e.message);
    } catch (e) {
      send.send('The file could not be read.');
    }
  }

  void cancel() {
    _cancelled = true;
    _iso?.kill(priority: Isolate.immediate);
    _port?.close();
  }
}

class LocationSavedController extends GetxController {
  final repo = LocationRepository.to;
  final svc = LocationSessionService.to;
  final prefs = LocationPrefs.to;

  final importing = false.obs;
  final importError = RxnString();
  GeoImportJob? _job;

  final recState = RecordState.idle.obs;
  final recPoints = <RoutePoint>[].obs;
  final recStatus = Rxn<ActualLocStatus>();
  final recError = RxnString();
  final recDistance = 0.0.obs;
  DateTime? _recStart;
  StreamSubscription<ActualFix>? _recSub;

  @override
  void onInit() {
    super.onInit();
    repo.ensureLoaded();
  }

  @override
  void onClose() {
    _job?.cancel();
    _recSub?.cancel();
    super.onClose();
  }

  // ── Import ──
  Future<(GeoImport, List<int>, String)?> pickAndParse() async {
    importError.value = null;
    FilePickerResult? res;
    try {
      res = await FilePicker.platform.pickFiles(type: FileType.any);
    } catch (e) {
      Logger.logs('pickFiles: $e');
      importError.value = 'The file picker could not be opened.';
      return null;
    }
    final f = res?.files.singleOrNull;
    if (f == null) return null;
    final name = f.name;
    final ext = name.contains('.') ? name.split('.').last.toLowerCase() : '';
    if (!const {'gpx', 'kml', 'xml'}.contains(ext)) {
      importError.value = 'Choose a .gpx or .kml file.';
      return null;
    }
    if (f.size > GeoFileLimits.maxBytes) {
      importError.value = 'File is larger than 25 MB and was not opened.';
      return null;
    }
    importing.value = true;
    try {
      final bytes = f.bytes ?? (f.path == null ? null : await File(f.path!).readAsBytes());
      if (bytes == null) throw GeoFileException('The file could not be read.');
      _job = GeoImportJob();
      final r = await _job!.run(bytes);
      if (r == null) return null; // cancelled
      if (r.isEmpty) {
        importError.value = 'No supported waypoints, routes or tracks were found.${r.warnings.isEmpty ? '' : ' ${r.warnings.join(' ')}'}';
        return null;
      }
      return (r, bytes, ext);
    } on GeoFileException catch (e) {
      importError.value = e.message;
      return null;
    } catch (e) {
      Logger.logs('import: $e');
      importError.value = 'The file could not be imported.';
      return null;
    } finally {
      importing.value = false;
      _job = null;
    }
  }

  void cancelImport() {
    _job?.cancel();
    importing.value = false;
  }

  Future<int> saveImport(GeoImport imp, {required bool keepOriginal, required List<int> bytes, required String ext}) async {
    var n = 0;
    String? original;
    if (keepOriginal) original = await repo.keepOriginal(bytes, ext == 'xml' ? imp.format.toLowerCase() : ext);
    for (final p in imp.places) {
      await repo.savePlace(label: p.name, point: GeoPoint(p.lat, p.lon), altitudeM: p.altitudeM);
      n++;
    }
    var first = true;
    for (final t in imp.tracks) {
      if (t.points.length < 2) continue;
      await repo.saveRoute(
        label: t.name,
        points: t.points,
        source: imp.format == 'KML' ? RouteSource.kml : RouteSource.gpx,
        settings: const PlaybackSettings(),
        originalFileRef: first ? original : null,
      );
      first = false;
      n++;
    }
    return n;
  }

  // ── Recording (foreground only, actual location) ──
  Future<void> startRecording() async {
    recError.value = null;
    if (svc.isActive && !svc.isInterrupted) {
      recError.value = 'Stop the mock session first: while mocking, the device location is the mock position, not your physical location.';
      return;
    }
    final src = Get.find<ActualLocationSource>();
    final st = await src.request();
    recStatus.value = st;
    if (st != ActualLocStatus.ready) return;
    recPoints.clear();
    recDistance.value = 0;
    _recStart = DateTime.now().toUtc();
    recState.value = RecordState.recording;
    _recSub = src.watch().listen((f) {
      if (f.isMocked) {
        stopRecording();
        recError.value = 'A mock-flagged fix arrived, so actual and mock positions cannot be separated. Recording stopped; mock fixes were not recorded.';
        return;
      }
      if (recPoints.length >= GeoFileLimits.maxPoints) {
        stopRecording();
        recError.value = 'Recording reached the 100,000-point limit.';
        return;
      }
      final last = recPoints.isEmpty ? null : recPoints.last;
      final t = f.time.millisecondsSinceEpoch;
      if (last != null && last.timeMs != null && t <= last.timeMs!) return; // keep timestamps strictly increasing
      if (last != null) recDistance.value += Geo.distanceM(GeoPoint(last.lat, last.lon), f.point);
      recPoints.add(RoutePoint(f.point.lat, f.point.lon, altitudeM: f.altitudeM, timeMs: t));
    }, onError: (Object e) async {
      Logger.logs('record: $e');
      stopRecording();
      recStatus.value = await src.status();
      recError.value = 'Location updates stopped: ${recStatus.value?.message ?? e}';
    });
  }

  void stopRecording() {
    _recSub?.cancel();
    _recSub = null;
    if (recState.value == RecordState.recording) recState.value = recPoints.length >= 2 ? RecordState.review : RecordState.idle;
    if (recState.value == RecordState.idle && recPoints.length < 2) recError.value ??= 'Fewer than two positions were recorded; nothing to save.';
  }

  Duration get recDuration => _recStart == null ? Duration.zero : DateTime.now().toUtc().difference(_recStart!);

  Future<void> saveRecording(String name) async {
    await repo.saveRoute(label: name, points: recPoints.toList(), source: RouteSource.recorded, settings: const PlaybackSettings(useOriginalTiming: true));
    discardRecording();
    DfFeedback.toast('Recorded route saved');
  }

  void discardRecording() {
    recPoints.clear();
    recDistance.value = 0;
    recState.value = RecordState.idle;
  }

  // ── Export ──
  Future<void> exportRoute(SavedRoute r, {required bool kml}) async {
    try {
      final pts = await repo.loadPoints(r);
      final t = ExportTrack(name: r.label, points: pts);
      final text = kml ? GeoFiles.toKml(name: r.label, tracks: [t]) : GeoFiles.toGpx(name: r.label, tracks: [t]);
      await DfFeedback.shareBytes(utf8.encode(text), '${_safe(r.label)}.${kml ? 'kml' : 'gpx'}', mime: kml ? 'application/vnd.google-earth.kml+xml' : 'application/gpx+xml');
    } catch (e) {
      Logger.logs('export route: $e');
      DfFeedback.toast('Could not export the route', error: true);
    }
  }

  Future<void> exportPlaces({required bool kml}) async {
    final places = [for (final p in repo.places) ImportedPlace(name: p.label, lat: p.lat, lon: p.lon, altitudeM: p.altitudeM)];
    if (places.isEmpty) return;
    final text = kml ? GeoFiles.toKml(name: 'DevFriend places', places: places) : GeoFiles.toGpx(name: 'DevFriend places', places: places);
    await DfFeedback.shareBytes(utf8.encode(text), 'devfriend-places.${kml ? 'kml' : 'gpx'}', mime: kml ? 'application/vnd.google-earth.kml+xml' : 'application/gpx+xml');
  }

  String _safe(String s) => s.replaceAll(RegExp(r'[^A-Za-z0-9_-]+'), '_');
}

class LocationSavedBinding implements Bindings {
  @override
  void dependencies() {
    Get.put(LocationSavedController());
  }
}

class LocationSavedView extends GetView<LocationSavedController> {
  const LocationSavedView({super.key});

  @override
  Widget build(BuildContext context) {
    final c = controller;
    return Obx(() {
      final repo = c.repo;
      return DfPage(
        title: 'Saved places & routes',
        toolId: 'loc.saved',
        body: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Wrap(spacing: 8, runSpacing: 8, children: [
              FilledButton.tonalIcon(onPressed: c.importing.value ? null : () => _import(context), icon: const Icon(Icons.file_upload_outlined), label: const Text('Import GPX / KML')),
              OutlinedButton.icon(
                onPressed: c.recState.value == RecordState.idle ? c.startRecording : null,
                icon: const Icon(Icons.fiber_manual_record_rounded),
                label: const Text('Record route'),
              ),
            ]),
            if (c.importing.value) ...[
              const SizedBox(height: 12),
              DfCard(
                child: Row(children: [
                  const SizedBox(width: 24, height: 24, child: CircularProgressIndicator(strokeWidth: 3)),
                  const SizedBox(width: 12),
                  const Expanded(child: Text('Reading file…')),
                  TextButton(onPressed: c.cancelImport, child: const Text('Cancel')),
                ]),
              ),
            ],
            if (c.importError.value != null) ...[const SizedBox(height: 12), DfBanner(c.importError.value!, tone: DfTone.error, title: 'Import failed')],
            if (repo.loadError.value != null) ...[const SizedBox(height: 12), DfBanner(repo.loadError.value!, tone: DfTone.error)],
            if (repo.skipped.value > 0) ...[const SizedBox(height: 12), DfBanner('${repo.skipped.value} damaged record(s) could not be read and are hidden.', tone: DfTone.warning)],
            _recordCard(context),
            const DfSectionHeader('Saved places'),
            if (!repo.loaded.value)
              const Center(child: CircularProgressIndicator())
            else if (repo.places.isEmpty)
              DfEmptyState(icon: Icons.place_outlined, title: 'No saved places', message: 'Save a location to reuse it.', action: 'Choose place', onAction: () => Get.toNamed(PageNames.location))
            else ...[
              DfListGroup(children: [for (final p in repo.places) _placeTile(context, p)]),
              const SizedBox(height: 8),
              Wrap(spacing: 8, runSpacing: 8, children: [
                OutlinedButton.icon(onPressed: () => c.exportPlaces(kml: false), icon: const Icon(Icons.ios_share_rounded, size: 18), label: const Text('Export places GPX')),
                OutlinedButton.icon(onPressed: () => c.exportPlaces(kml: true), icon: const Icon(Icons.ios_share_rounded, size: 18), label: const Text('Export places KML')),
              ]),
            ],
            const DfSectionHeader('Saved routes'),
            if (repo.loaded.value && repo.routes.isEmpty)
              DfEmptyState(icon: Icons.route_outlined, title: 'No saved routes', message: 'Build, import or record a test route.', action: 'Build a route', onAction: () => Get.toNamed(PageNames.locRoute))
            else
              DfListGroup(children: [for (final r in repo.routes) _routeTile(context, r)]),
            const DfSectionHeader('Saved geofences'),
            if (repo.loaded.value && repo.geofences.isEmpty)
              Text('No saved geofences.', style: context.tt.bodyMedium)
            else
              DfListGroup(children: [
                for (final g in repo.geofences)
                  DfTile(
                    title: g.label,
                    subtitle: g.kind == FenceKind.circle ? 'Circle · ${g.radiusM.toStringAsFixed(0)} m' : 'Polygon · ${g.vertices.length} vertices',
                    icon: Icons.radar_rounded,
                    module: 'LOC',
                    onTap: () => Get.toNamed(PageNames.locGeofence, arguments: {'geofenceId': g.id}),
                  ),
              ]),
            const SizedBox(height: DfTokens.s16),
          ],
        ),
      );
    });
  }

  Widget _recordCard(BuildContext context) {
    final c = controller;
    if (c.recState.value == RecordState.idle && c.recError.value == null && (c.recStatus.value == null || c.recStatus.value == ActualLocStatus.ready)) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: DfCard(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Wrap(spacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
              Text('Route recording', style: context.tt.titleMedium?.copyWith(fontWeight: FontWeight.w700)),
              LocStatusChip(
                switch (c.recState.value) {
                  RecordState.idle => 'Not recording',
                  RecordState.recording => 'Recording actual location',
                  RecordState.review => 'Review',
                },
                tone: c.recState.value == RecordState.recording ? DfTone.error : DfTone.neutral,
                icon: c.recState.value == RecordState.recording ? Icons.fiber_manual_record_rounded : null,
              ),
            ]),
            if (c.recStatus.value != null && c.recStatus.value != ActualLocStatus.ready) ...[
              const SizedBox(height: 8),
              DfBanner(c.recStatus.value!.message, tone: DfTone.warning, action: 'Open settings', onAction: () {
                final src = Get.find<ActualLocationSource>();
                c.recStatus.value == ActualLocStatus.serviceOff ? src.openLocationSettings() : src.openAppSettings();
              }),
            ],
            if (c.recError.value != null) ...[const SizedBox(height: 8), DfBanner(c.recError.value!, tone: DfTone.warning)],
            if (c.recState.value != RecordState.idle) ...[
              const SizedBox(height: 8),
              Text('${c.recPoints.length} positions · ${formatDistance(c.recDistance.value)}', style: context.tt.bodyMedium),
              Text('Foreground only: keep DevFriend open while recording. Only recorded while this is active.', style: context.tt.bodySmall),
              const SizedBox(height: 8),
              Wrap(spacing: 8, runSpacing: 8, children: [
                if (c.recState.value == RecordState.recording)
                  FilledButton.icon(onPressed: c.stopRecording, icon: const Icon(Icons.stop_rounded), label: const Text('Stop recording')),
                if (c.recState.value == RecordState.review) ...[
                  FilledButton.icon(
                    onPressed: () async {
                      final n = await askText(context, title: 'Save recorded route', label: 'Route name');
                      if (n != null) await c.saveRecording(n);
                    },
                    icon: const Icon(Icons.save_outlined),
                    label: const Text('Save'),
                  ),
                  OutlinedButton(
                    onPressed: () async {
                      if (await DfFeedback.confirm('Discard recording?', 'The recorded positions will be deleted.', confirm: 'Discard', destructive: true)) c.discardRecording();
                    },
                    child: const Text('Discard'),
                  ),
                ],
              ]),
            ],
          ],
        ),
      ),
    );
  }

  Widget _placeTile(BuildContext context, SavedPlace p) {
    final c = controller;
    return DfTile(
      title: p.label,
      subtitle: CoordinateParser.format(p.point, precision: 5),
      icon: p.favorite ? Icons.star_rounded : Icons.place_outlined,
      module: 'LOC',
      trailing: PopupMenuButton<String>(
        tooltip: 'Place actions',
        onSelected: (v) async {
          switch (v) {
            case 'use':
              Get.toNamed(PageNames.location, arguments: {'placeId': p.id});
            case 'copy':
              DfFeedback.copy(CoordinateParser.format(p.point), what: 'Coordinates');
            case 'fav':
              await c.repo.updatePlace(p.copyWith(favorite: !p.favorite));
            case 'rename':
              final n = await askText(context, title: 'Rename place', initial: p.label);
              if (n != null && n.trim().isNotEmpty) await c.repo.updatePlace(p.copyWith(label: n.trim()));
            case 'delete':
              if (await DfFeedback.confirm('Delete place?', 'Remove "${p.label}" from this device?', confirm: 'Delete', destructive: true)) await c.repo.deletePlace(p.id);
          }
        },
        itemBuilder: (_) => [
          const PopupMenuItem(value: 'use', child: Text('Use as mock location')),
          const PopupMenuItem(value: 'copy', child: Text('Copy coordinates')),
          PopupMenuItem(value: 'fav', child: Text(p.favorite ? 'Remove favorite' : 'Mark favorite')),
          const PopupMenuItem(value: 'rename', child: Text('Rename')),
          const PopupMenuItem(value: 'delete', child: Text('Delete')),
        ],
      ),
      onTap: () => Get.toNamed(PageNames.location, arguments: {'placeId': p.id}),
    );
  }

  Widget _routeTile(BuildContext context, SavedRoute r) {
    final c = controller;
    return DfTile(
      title: r.label,
      subtitle: '${r.source.label} · ${r.pointCount} points · ${formatDistance(r.distanceM)}${r.hasTimes ? ' · timed' : ''}',
      icon: Icons.route_rounded,
      module: 'LOC',
      trailing: PopupMenuButton<String>(
        tooltip: 'Route actions',
        onSelected: (v) async {
          switch (v) {
            case 'open':
              Get.toNamed(PageNames.locRoute, arguments: {'routeId': r.id});
            case 'gpx':
              await c.exportRoute(r, kml: false);
            case 'kml':
              await c.exportRoute(r, kml: true);
            case 'rename':
              final n = await askText(context, title: 'Rename route', initial: r.label);
              if (n != null && n.trim().isNotEmpty) await c.repo.updateRouteMeta(r.copyWith(label: n.trim()));
            case 'delete':
              if (await DfFeedback.confirm('Delete route?', 'Remove "${r.label}" and its files from this device?', confirm: 'Delete', destructive: true)) await c.repo.deleteRoute(r.id);
          }
        },
        itemBuilder: (_) => const [
          PopupMenuItem(value: 'open', child: Text('Open in route simulator')),
          PopupMenuItem(value: 'gpx', child: Text('Export GPX')),
          PopupMenuItem(value: 'kml', child: Text('Export KML')),
          PopupMenuItem(value: 'rename', child: Text('Rename')),
          PopupMenuItem(value: 'delete', child: Text('Delete')),
        ],
      ),
      onTap: () => Get.toNamed(PageNames.locRoute, arguments: {'routeId': r.id}),
    );
  }

  Future<void> _import(BuildContext context) async {
    final c = controller;
    final res = await c.pickAndParse();
    if (res == null || !context.mounted) return;
    final (imp, bytes, ext) = res;
    final keep = false.obs;
    final ok = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text('Import report', style: ctx.tt.titleLarge),
                const SizedBox(height: 4),
                Text('${imp.format}${imp.name == null ? '' : ' · ${imp.name}'} · ${imp.pointCount} points', style: ctx.tt.bodyMedium),
                const SizedBox(height: 12),
                if (imp.places.isNotEmpty) Text('${imp.places.length} waypoint(s) → saved places'),
                for (final t in imp.tracks)
                  Padding(
                    padding: const EdgeInsets.only(top: 6),
                    child: Text(
                      '${t.kind.name[0].toUpperCase()}${t.kind.name.substring(1)} "${t.name}": ${t.points.length} points, '
                      '${t.points.length >= 2 ? formatDistance(RoutePlan.build(t.points).totalM) : 'too short'}'
                      '${t.hasTimes ? ', timestamps' : ''}${t.hasAltitude ? ', altitude' : ''}\n'
                      'Starts at ${CoordinateParser.format(GeoPoint(t.points.first.lat, t.points.first.lon), precision: 5)}',
                    ),
                  ),
                if (imp.warnings.isNotEmpty) ...[const SizedBox(height: 12), DfBanner(imp.warnings.join('\n'), tone: DfTone.warning, title: 'Notes')],
                Obx(
                  () => CheckboxListTile(
                    contentPadding: EdgeInsets.zero,
                    value: keep.value,
                    onChanged: (v) => keep.value = v ?? false,
                    title: const Text('Keep a copy of the original file'),
                  ),
                ),
                FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Save all')),
                TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
              ],
            ),
          ),
        ),
    );
    if (ok != true) return;
    try {
      final n = await c.saveImport(imp, keepOriginal: keep.value, bytes: bytes, ext: ext);
      DfFeedback.toast('Imported $n item(s)');
    } catch (e) {
      Logger.logs('save import: $e');
      DfFeedback.toast('Import could not be saved', error: true);
    }
  }
}
