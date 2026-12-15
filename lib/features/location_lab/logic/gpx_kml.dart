import 'dart:convert';

import 'package:xml/xml.dart';

import '../../../core/platform/contracts/location_engine.dart';
import 'geo.dart';

/// GPX 1.1 / KML 2.2 import and export (spec §7.3, LOC-12).
///
/// Safety: documents with a DOCTYPE or ENTITY declaration are rejected outright (GPX/KML never need
/// them), so no external entity can be resolved; KML NetworkLinks are reported and never followed;
/// nothing embedded is executed. Size and point limits are enforced before and during parsing.
class GeoFileLimits {
  GeoFileLimits._();
  static const int maxBytes = 25 * 1024 * 1024;
  static const int maxPoints = 100000;
}

class GeoFileException implements Exception {
  GeoFileException(this.message);
  final String message;
  @override
  String toString() => message;
}

enum TrackKind { route, track, line }

class ImportedTrack {
  ImportedTrack({required this.name, required this.kind, required this.points});
  final String name;
  final TrackKind kind;
  final List<RoutePoint> points;

  bool get hasTimes => points.isNotEmpty && points.every((p) => p.timeMs != null);
  bool get hasAltitude => points.any((p) => p.altitudeM != null);
}

class ImportedPlace {
  ImportedPlace({required this.name, required this.lat, required this.lon, this.altitudeM, this.timeMs});
  final String name;
  final double lat;
  final double lon;
  final double? altitudeM;
  final int? timeMs;
}

class GeoImport {
  GeoImport({required this.format, required this.name, required this.places, required this.tracks, required this.warnings});
  final String format; // GPX | KML
  final String? name;
  final List<ImportedPlace> places;
  final List<ImportedTrack> tracks;
  final List<String> warnings;

  int get pointCount => places.length + tracks.fold(0, (s, t) => s + t.points.length);
  bool get isEmpty => places.isEmpty && tracks.isEmpty;
}

/// A route or place set to export.
class ExportTrack {
  const ExportTrack({required this.name, required this.points});
  final String name;
  final List<RoutePoint> points;
}

class GeoFiles {
  GeoFiles._();

  static const dfNs = 'urn:devfriend:gpx:1';

  /// Entry point used from a background isolate: bytes → import (or [GeoFileException]).
  static GeoImport parseBytes(List<int> bytes, {String? fileName, int maxPoints = GeoFileLimits.maxPoints}) {
    if (bytes.length > GeoFileLimits.maxBytes) {
      throw GeoFileException('File is larger than ${GeoFileLimits.maxBytes ~/ (1024 * 1024)} MB.');
    }
    String text;
    try {
      text = utf8.decode(bytes);
    } on FormatException {
      throw GeoFileException('File is not valid UTF-8 text.');
    }
    return parse(text, maxPoints: maxPoints);
  }

  static GeoImport parse(String text, {int maxPoints = GeoFileLimits.maxPoints}) {
    if (text.length > GeoFileLimits.maxBytes) throw GeoFileException('File is too large.');
    // Whole-document scan: a DOCTYPE can follow arbitrarily long comments, so checking a prefix is not enough.
    if (RegExp(r'<!DOCTYPE|<!ENTITY', caseSensitive: false).hasMatch(text)) {
      throw GeoFileException('Files with DOCTYPE or entity declarations are not accepted.');
    }
    XmlDocument doc;
    try {
      doc = XmlDocument.parse(text.startsWith('﻿') ? text.substring(1) : text);
    } on XmlException catch (e) {
      throw GeoFileException('Malformed XML: ${e.message}');
    }
    final root = doc.rootElement;
    switch (root.localName.toLowerCase()) {
      case 'gpx':
        return _parseGpx(root, maxPoints);
      case 'kml':
        return _parseKml(root, maxPoints);
      default:
        throw GeoFileException('Not a GPX or KML file (root element <${root.localName}>).');
    }
  }

  // ───────────── GPX ─────────────

  static GeoImport _parseGpx(XmlElement root, int maxPoints) {
    final warnings = <String>[];
    final counter = _Counter(maxPoints);
    var skipped = 0;
    final places = <ImportedPlace>[];
    final tracks = <ImportedTrack>[];

    RoutePoint? pt(XmlElement e) {
      final lat = double.tryParse(e.getAttribute('lat') ?? '');
      final lon = double.tryParse(e.getAttribute('lon') ?? '');
      if (lat == null || lon == null || !Geo.isValidLat(lat) || !Geo.isValidLon(lon)) {
        skipped++;
        return null;
      }
      counter.add();
      final ele = double.tryParse(_childText(e, 'ele') ?? '');
      final time = _time(_childText(e, 'time'));
      var dwell = 0;
      final ext = _child(e, 'extensions');
      if (ext != null) {
        final dw = ext.descendants.whereType<XmlElement>().where((x) => x.localName == 'dwellSec').firstOrNull;
        dwell = (int.tryParse(dw?.innerText.trim() ?? '') ?? 0).clamp(0, 600);
      }
      return RoutePoint(lat, lon, dwellSec: dwell, altitudeM: ele != null && ele.isFinite ? ele : null, timeMs: time);
    }

    for (final e in _children(root, 'wpt')) {
      final p = pt(e);
      if (p != null) places.add(ImportedPlace(name: _childText(e, 'name') ?? 'Waypoint ${places.length + 1}', lat: p.lat, lon: p.lon, altitudeM: p.altitudeM, timeMs: p.timeMs));
    }
    for (final r in _children(root, 'rte')) {
      final pts = [for (final e in _children(r, 'rtept')) pt(e)].whereType<RoutePoint>().toList();
      if (pts.isNotEmpty) tracks.add(ImportedTrack(name: _childText(r, 'name') ?? 'Route ${tracks.length + 1}', kind: TrackKind.route, points: pts));
    }
    for (final t in _children(root, 'trk')) {
      final segs = _children(t, 'trkseg').toList();
      final pts = <RoutePoint>[];
      for (final s in segs) {
        for (final e in _children(s, 'trkpt')) {
          final p = pt(e);
          if (p != null) pts.add(p);
        }
      }
      if (segs.length > 1) warnings.add('Track "${_childText(t, 'name') ?? 'unnamed'}" has ${segs.length} segments; they were joined in order.');
      if (pts.isNotEmpty) tracks.add(ImportedTrack(name: _childText(t, 'name') ?? 'Track ${tracks.length + 1}', kind: TrackKind.track, points: pts));
    }
    if (skipped > 0) warnings.add('$skipped point(s) with missing or out-of-range coordinates were skipped.');
    for (final t in tracks) {
      final timed = t.points.where((p) => p.timeMs != null).length;
      if (timed > 0 && timed < t.points.length) warnings.add('"${t.name}": only $timed of ${t.points.length} points have timestamps.');
    }
    final name = _childText(_child(root, 'metadata') ?? root, 'name');
    return GeoImport(format: 'GPX', name: name, places: places, tracks: tracks, warnings: warnings);
  }

  // ───────────── KML ─────────────

  static GeoImport _parseKml(XmlElement root, int maxPoints) {
    final warnings = <String>[];
    final counter = _Counter(maxPoints);
    var skipped = 0;
    final places = <ImportedPlace>[];
    final tracks = <ImportedTrack>[];
    final links = root.descendants.whereType<XmlElement>().where((e) => e.localName == 'NetworkLink').length;
    if (links > 0) warnings.add('$links NetworkLink(s) were ignored; remote content is never fetched.');

    List<RoutePoint> coords(XmlElement geom) {
      final c = _child(geom, 'coordinates');
      if (c == null) return const [];
      final out = <RoutePoint>[];
      for (final tuple in c.innerText.trim().split(RegExp(r'\s+'))) {
        if (tuple.isEmpty) continue;
        final parts = tuple.split(',');
        final lon = parts.isNotEmpty ? double.tryParse(parts[0]) : null;
        final lat = parts.length > 1 ? double.tryParse(parts[1]) : null;
        final alt = parts.length > 2 ? double.tryParse(parts[2]) : null;
        if (lat == null || lon == null || !Geo.isValidLat(lat) || !Geo.isValidLon(lon)) {
          skipped++;
          continue;
        }
        counter.add();
        out.add(RoutePoint(lat, lon, altitudeM: alt != null && alt.isFinite ? alt : null));
      }
      return out;
    }

    var unsupported = 0;
    for (final pm in root.descendants.whereType<XmlElement>().where((e) => e.localName == 'Placemark')) {
      final name = _childText(pm, 'name');
      final geoms = pm.descendants.whereType<XmlElement>().toList();
      var found = false;
      for (final g in geoms) {
        if (g.localName == 'Point') {
          final c = coords(g);
          if (c.isNotEmpty) {
            places.add(ImportedPlace(name: name ?? 'Placemark ${places.length + 1}', lat: c.first.lat, lon: c.first.lon, altitudeM: c.first.altitudeM, timeMs: _time(_childText(_child(pm, 'TimeStamp') ?? pm, 'when'))));
            found = true;
          }
        } else if (g.localName == 'LineString') {
          final c = coords(g);
          if (c.isNotEmpty) {
            tracks.add(ImportedTrack(name: name ?? 'Line ${tracks.length + 1}', kind: TrackKind.line, points: c));
            found = true;
          }
        }
      }
      if (!found) unsupported++;
    }
    if (unsupported > 0) warnings.add('$unsupported placemark(s) without a supported Point or LineString were skipped.');
    if (skipped > 0) warnings.add('$skipped coordinate tuple(s) were malformed or out of range and were skipped.');
    if (tracks.isNotEmpty) warnings.add('KML lines carry no per-point timestamps; use fixed-speed playback.');
    final docName = _childText(_child(root, 'Document') ?? root, 'name');
    return GeoImport(format: 'KML', name: docName, places: places, tracks: tracks, warnings: warnings);
  }

  // ───────────── Export ─────────────

  /// GPX 1.1: places as `wpt`; a fully timed route as `trk`, otherwise `rte`. Dwell is kept in a
  /// DevFriend extension so it survives a round trip.
  static String toGpx({String? name, List<ImportedPlace> places = const [], List<ExportTrack> tracks = const []}) {
    final b = XmlBuilder();
    b.processing('xml', 'version="1.0" encoding="UTF-8"');
    b.element('gpx', attributes: {'version': '1.1', 'creator': 'DevFriend', 'xmlns': 'http://www.topografix.com/GPX/1/1', 'xmlns:df': dfNs}, nest: () {
      b.element('metadata', nest: () {
        if (name != null) b.element('name', nest: name);
      });
      for (final p in places) {
        b.element('wpt', attributes: {'lat': _c(p.lat), 'lon': _c(p.lon)}, nest: () {
          if (p.altitudeM != null) b.element('ele', nest: _n(p.altitudeM!));
          if (p.timeMs != null) b.element('time', nest: _iso(p.timeMs!));
          b.element('name', nest: p.name);
        });
      }
      for (final t in tracks) {
        final timed = t.points.isNotEmpty && t.points.every((p) => p.timeMs != null);
        void point(String tag, RoutePoint p) => b.element(tag, attributes: {'lat': _c(p.lat), 'lon': _c(p.lon)}, nest: () {
              if (p.altitudeM != null) b.element('ele', nest: _n(p.altitudeM!));
              if (p.timeMs != null) b.element('time', nest: _iso(p.timeMs!));
              if (p.dwellSec > 0) b.element('extensions', nest: () => b.element('df:dwellSec', nest: '${p.dwellSec}'));
            });
        if (timed) {
          b.element('trk', nest: () {
            b.element('name', nest: t.name);
            b.element('trkseg', nest: () {
              for (final p in t.points) {
                point('trkpt', p);
              }
            });
          });
        } else {
          b.element('rte', nest: () {
            b.element('name', nest: t.name);
            for (final p in t.points) {
              point('rtept', p);
            }
          });
        }
      }
    });
    return b.buildDocument().toXmlString(pretty: true);
  }

  /// KML 2.2: places as Point placemarks, routes as LineString placemarks (altitude where known).
  static String toKml({String? name, List<ImportedPlace> places = const [], List<ExportTrack> tracks = const []}) {
    final b = XmlBuilder();
    b.processing('xml', 'version="1.0" encoding="UTF-8"');
    b.element('kml', attributes: {'xmlns': 'http://www.opengis.net/kml/2.2'}, nest: () {
      b.element('Document', nest: () {
        if (name != null) b.element('name', nest: name);
        for (final p in places) {
          b.element('Placemark', nest: () {
            b.element('name', nest: p.name);
            if (p.timeMs != null) b.element('TimeStamp', nest: () => b.element('when', nest: _iso(p.timeMs!)));
            b.element('Point', nest: () => b.element('coordinates', nest: _kc(p.lat, p.lon, p.altitudeM)));
          });
        }
        for (final t in tracks) {
          b.element('Placemark', nest: () {
            b.element('name', nest: t.name);
            b.element('LineString', nest: () {
              if (t.points.any((p) => p.altitudeM != null)) b.element('altitudeMode', nest: 'absolute');
              b.element('coordinates', nest: t.points.map((p) => _kc(p.lat, p.lon, p.altitudeM)).join(' '));
            });
          });
        }
      });
    });
    return b.buildDocument().toXmlString(pretty: true);
  }

  // ───────────── helpers ─────────────

  static String _c(double v) {
    final s = v.toStringAsFixed(8);
    return s.contains('.') ? s.replaceFirst(RegExp(r'0+$'), '').replaceFirst(RegExp(r'\.$'), '.0') : s;
  }

  static String _n(double v) => v == v.roundToDouble() ? v.toStringAsFixed(1) : v.toStringAsFixed(2);
  static String _kc(double lat, double lon, double? alt) => alt == null ? '${_c(lon)},${_c(lat)}' : '${_c(lon)},${_c(lat)},${_n(alt)}';
  static String _iso(int ms) => DateTime.fromMillisecondsSinceEpoch(ms, isUtc: true).toIso8601String();

  static int? _time(String? s) {
    if (s == null || s.trim().isEmpty) return null;
    final d = DateTime.tryParse(s.trim());
    return d?.toUtc().millisecondsSinceEpoch;
  }

  static Iterable<XmlElement> _children(XmlElement e, String local) => e.childElements.where((c) => c.localName == local);
  static XmlElement? _child(XmlElement e, String local) => _children(e, local).firstOrNull;
  static String? _childText(XmlElement e, String local) {
    final c = _child(e, local);
    final t = c?.innerText.trim();
    return t == null || t.isEmpty ? null : t;
  }
}

class _Counter {
  _Counter(this.max);
  final int max;
  int n = 0;
  void add() {
    if (++n > max) throw GeoFileException('File has more than $max points.');
  }
}
