import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';

import 'package:devfriend/core/platform/contracts/location_engine.dart';
import 'package:devfriend/features/location_lab/logic/gpx_kml.dart';

void main() {
  const t0 = 1700000000000; // 2023-11-14T22:13:20Z
  final route = [
    const RoutePoint(51.5007292, -0.1246254, altitudeM: 12.5, timeMs: t0),
    const RoutePoint(51.5033635, -0.1195900, dwellSec: 30, altitudeM: 15, timeMs: t0 + 60000),
    const RoutePoint(-33.8567844, 151.2152967, altitudeM: -3.25, timeMs: t0 + 120000),
  ];

  group('GPX 1.1', () {
    test('timed route round-trips as trk with time, altitude and dwell', () {
      final gpx = GeoFiles.toGpx(name: 'Test & <route>', tracks: [ExportTrack(name: 'Walk', points: route)]);
      expect(gpx, startsWith('<?xml version="1.0" encoding="UTF-8"?>'));
      expect(gpx, contains('<trk>'));
      expect(gpx, contains('xmlns="http://www.topografix.com/GPX/1/1"'));
      expect(gpx, contains('Test &amp; &lt;route>'));
      final imp = GeoFiles.parse(gpx);
      expect(imp.format, 'GPX');
      expect(imp.name, 'Test & <route>');
      expect(imp.tracks, hasLength(1));
      final t = imp.tracks.single;
      expect(t.kind, TrackKind.track);
      expect(t.name, 'Walk');
      expect(t.hasTimes, isTrue);
      expect(t.points, hasLength(3));
      for (var i = 0; i < 3; i++) {
        expect(t.points[i].lat, closeTo(route[i].lat, 1e-8));
        expect(t.points[i].lon, closeTo(route[i].lon, 1e-8));
        expect(t.points[i].altitudeM, route[i].altitudeM);
        expect(t.points[i].timeMs, route[i].timeMs);
        expect(t.points[i].dwellSec, route[i].dwellSec);
      }
    });

    test('untimed route exports as rte without time elements', () {
      final pts = [const RoutePoint(10, 20), const RoutePoint(10.5, 20.5)];
      final gpx = GeoFiles.toGpx(tracks: [ExportTrack(name: 'Plan', points: pts)]);
      expect(gpx, contains('<rte>'));
      expect(gpx, isNot(contains('<time>')));
      expect(gpx, isNot(contains('<ele>')));
      final t = GeoFiles.parse(gpx).tracks.single;
      expect(t.kind, TrackKind.route);
      expect(t.hasTimes, isFalse);
      expect(t.points.map((p) => [p.lat, p.lon]), [
        [10.0, 20.0],
        [10.5, 20.5],
      ]);
    });

    test('waypoints become places; multi-segment tracks are joined with a warning', () {
      const doc = '''<?xml version="1.0"?>
<gpx version="1.1" creator="x" xmlns="http://www.topografix.com/GPX/1/1">
  <wpt lat="1.5" lon="2.5"><ele>7</ele><name>Gate</name></wpt>
  <trk><name>T</name>
    <trkseg><trkpt lat="0" lon="0"/><trkpt lat="0" lon="0.001"/></trkseg>
    <trkseg><trkpt lat="0" lon="0.002"/></trkseg>
  </trk>
</gpx>''';
      final imp = GeoFiles.parse(doc);
      expect(imp.places.single.name, 'Gate');
      expect(imp.places.single.altitudeM, 7);
      expect(imp.tracks.single.points, hasLength(3));
      expect(imp.warnings.join(), contains('2 segments'));
      expect(imp.pointCount, 4);
    });

    test('out-of-range and missing coordinates are skipped and reported', () {
      const doc = '<gpx xmlns="http://www.topografix.com/GPX/1/1"><rte>'
          '<rtept lat="91" lon="0"/><rtept lat="1" lon="1"/><rtept lon="2"/><rtept lat="NaN" lon="1"/><rtept lat="2" lon="2"/>'
          '</rte></gpx>';
      final imp = GeoFiles.parse(doc);
      expect(imp.tracks.single.points, hasLength(2));
      expect(imp.warnings.join(), contains('3 point(s)'));
    });

    test('partially timed track is reported', () {
      const doc = '<gpx><trk><trkseg><trkpt lat="0" lon="0"><time>2024-01-01T00:00:00Z</time></trkpt><trkpt lat="0" lon="1"/></trkseg></trk></gpx>';
      final imp = GeoFiles.parse(doc);
      expect(imp.tracks.single.hasTimes, isFalse);
      expect(imp.warnings.join(), contains('only 1 of 2'));
    });
  });

  group('KML 2.2', () {
    test('LineString and Point round-trip with altitude', () {
      final kml = GeoFiles.toKml(
        name: 'Doc',
        places: [ImportedPlace(name: 'Office', lat: 24.8607, lon: 67.0011, altitudeM: 8)],
        tracks: [ExportTrack(name: 'Line', points: route)],
      );
      expect(kml, contains('xmlns="http://www.opengis.net/kml/2.2"'));
      expect(kml, contains('<altitudeMode>absolute</altitudeMode>'));
      final imp = GeoFiles.parse(kml);
      expect(imp.format, 'KML');
      expect(imp.name, 'Doc');
      expect(imp.places.single.name, 'Office');
      expect(imp.places.single.altitudeM, 8);
      final t = imp.tracks.single;
      expect(t.kind, TrackKind.line);
      for (var i = 0; i < 3; i++) {
        expect(t.points[i].lat, closeTo(route[i].lat, 1e-8));
        expect(t.points[i].lon, closeTo(route[i].lon, 1e-8));
        expect(t.points[i].altitudeM, route[i].altitudeM);
        expect(t.points[i].timeMs, isNull); // KML lines carry no per-point time
      }
      expect(imp.warnings.join(), contains('fixed-speed'));
    });

    test('NetworkLink is ignored, unsupported placemarks and bad tuples reported', () {
      const doc = '''<kml xmlns="http://www.opengis.net/kml/2.2"><Document>
  <NetworkLink><Link><href>https://example.invalid/x.kml</href></Link></NetworkLink>
  <Placemark><name>P</name><Point><coordinates>67.0,24.8</coordinates></Point></Placemark>
  <Placemark><name>Poly</name><Polygon/></Placemark>
  <Placemark><name>L</name><LineString><coordinates>0,0 1,1 bad 200,0 2,2,5</coordinates></LineString></Placemark>
</Document></kml>''';
      final imp = GeoFiles.parse(doc);
      expect(imp.places.single.lat, 24.8);
      expect(imp.places.single.lon, 67.0);
      expect(imp.tracks.single.points, hasLength(3));
      expect(imp.tracks.single.points.last.altitudeM, 5);
      final w = imp.warnings.join('\n');
      expect(w, contains('NetworkLink'));
      expect(w, contains('1 placemark(s)'));
      expect(w, contains('2 coordinate tuple(s)'));
    });
  });

  group('Malformed and unsafe input', () {
    test('external entities / DOCTYPE are rejected (XXE)', () {
      const xxe = '<?xml version="1.0"?><!DOCTYPE gpx [<!ENTITY xxe SYSTEM "file:///etc/passwd">]><gpx><wpt lat="0" lon="0"><name>&xxe;</name></wpt></gpx>';
      expect(() => GeoFiles.parse(xxe), throwsA(isA<GeoFileException>().having((e) => e.message, 'message', contains('DOCTYPE'))));
      // A DOCTYPE hidden after a long comment is still rejected.
      final padded = '<?xml version="1.0"?><!--${'x' * 10000}--><!doctype kml><kml/>';
      expect(() => GeoFiles.parse(padded), throwsA(isA<GeoFileException>()));
    });

    test('malformed XML, wrong root and non-UTF-8 bytes', () {
      expect(() => GeoFiles.parse('<gpx><trk>'), throwsA(isA<GeoFileException>().having((e) => e.message, 'm', contains('Malformed'))));
      expect(() => GeoFiles.parse('not xml at all'), throwsA(isA<GeoFileException>()));
      expect(() => GeoFiles.parse('<html><body/></html>'), throwsA(isA<GeoFileException>().having((e) => e.message, 'm', contains('Not a GPX or KML'))));
      expect(() => GeoFiles.parseBytes([0x3C, 0x67, 0xFF, 0xFE]), throwsA(isA<GeoFileException>().having((e) => e.message, 'm', contains('UTF-8'))));
    });

    test('oversized file and too many points are rejected', () {
      expect(() => GeoFiles.parseBytes(List<int>.filled(GeoFileLimits.maxBytes + 1, 0x20)), throwsA(isA<GeoFileException>().having((e) => e.message, 'm', contains('25 MB'))));
      final many = StringBuffer('<gpx><rte>');
      for (var i = 0; i < 11; i++) {
        many.write('<rtept lat="0" lon="${i / 1000}"/>');
      }
      many.write('</rte></gpx>');
      expect(() => GeoFiles.parse(many.toString(), maxPoints: 10), throwsA(isA<GeoFileException>().having((e) => e.message, 'm', contains('more than 10'))));
      expect(GeoFiles.parse(many.toString(), maxPoints: 11).tracks.single.points, hasLength(11));
    });

    test('empty but valid documents import nothing', () {
      expect(GeoFiles.parse('<gpx version="1.1"/>').isEmpty, isTrue);
      expect(GeoFiles.parseBytes(utf8.encode('﻿<kml><Document/></kml>')).isEmpty, isTrue);
    });
  });
}
