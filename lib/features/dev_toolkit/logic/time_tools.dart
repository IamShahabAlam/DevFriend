import 'package:timezone/data/latest_all.dart' as tzdata;
import 'package:timezone/timezone.dart' as tz;

import 'rational.dart';

/// KIT-10 date/timestamp conversion with the IANA database (`package:timezone`). The input unit is
/// always explicit (seconds vs milliseconds); wall-clock times that fall in a DST gap or overlap are
/// reported, never silently shifted.
enum TimeInput {
  unixSeconds('Unix seconds'),
  unixMillis('Unix milliseconds'),
  iso8601('ISO 8601 / date-time');

  const TimeInput(this.label);
  final String label;
}

enum WallKind { normal, gap, overlap }

class WallResolution {
  const WallResolution(this.kind, this.instants, {this.offsetsMinutes = const []});
  final WallKind kind;

  /// UTC instants (ms) the wall time maps to: 1 normally, 2 in an overlap (earlier first), 0 in a gap.
  final List<int> instants;
  final List<int> offsetsMinutes; // offsets of the two sides around a transition
}

class ZoneView {
  const ZoneView(this.zone, this.offset, this.abbreviation, this.isDst, this.wall);
  final String zone;
  final Duration offset;
  final String abbreviation;
  final bool isDst;
  final DateTime wall; // wall-clock fields (isUtc true, but represents local wall time)
}

class TimeConversion {
  const TimeConversion({required this.utc, required this.target, this.device, this.notes = const [], this.alternatives = const []});
  final DateTime utc;
  final ZoneView target;
  final ZoneView? device;
  final List<String> notes;

  /// Other valid interpretations (the later instant of an ambiguous wall time).
  final List<DateTime> alternatives;

  int get seconds => (utc.millisecondsSinceEpoch / 1000).floor();
  int get millis => utc.millisecondsSinceEpoch;
}

class TimeError implements Exception {
  const TimeError(this.message);
  final String message;
  @override
  String toString() => message;
}

class TimeTools {
  TimeTools._();

  static bool _ready = false;

  /// Loads the embedded IANA database once (synchronous, no I/O).
  static void ensureInitialized() {
    if (_ready) return;
    tzdata.initializeTimeZones();
    _ready = true;
  }

  static const commonZones = [
    'UTC',
    'Europe/London',
    'Europe/Berlin',
    'America/New_York',
    'America/Chicago',
    'America/Los_Angeles',
    'America/Sao_Paulo',
    'Asia/Dubai',
    'Asia/Karachi',
    'Asia/Kolkata',
    'Asia/Singapore',
    'Asia/Tokyo',
    'Australia/Sydney',
  ];

  static List<String> allZones() {
    ensureInitialized();
    return tz.timeZoneDatabase.locations.keys.toList()..sort();
  }

  static tz.Location location(String name) {
    ensureInitialized();
    if (name == 'UTC') return tz.UTC;
    try {
      return tz.getLocation(name);
    } catch (_) {
      throw TimeError('Unknown time zone "$name".');
    }
  }

  static const _maxMs = 8640000000000000;

  /// A hint when the digits look like the other unit (never changes the user's choice).
  static String? unitHint(TimeInput unit, String input) {
    final digits = input.trim().replaceFirst('-', '').split('.').first;
    if (!RegExp(r'^\d+$').hasMatch(digits)) return null;
    if (unit == TimeInput.unixSeconds && digits.length >= 12) return 'This has ${digits.length} digits: it looks like milliseconds. Switch the unit if so.';
    if (unit == TimeInput.unixMillis && digits.length <= 10 && digits.length >= 9) return 'This has ${digits.length} digits: it looks like seconds. Switch the unit if so.';
    return null;
  }

  static ZoneView view(DateTime utc, String zone) {
    final loc = location(zone);
    final t = loc.timeZone(utc.millisecondsSinceEpoch);
    final wall = DateTime.fromMillisecondsSinceEpoch(utc.millisecondsSinceEpoch + t.offset.inMilliseconds, isUtc: true);
    return ZoneView(zone, t.offset, t.abbreviation, t.isDst, wall);
  }

  /// Resolves a wall-clock time in [zone]: detects DST gaps (nonexistent times) and overlaps
  /// (ambiguous times).
  static WallResolution resolveWall(String zone, int year, int month, int day, int hour, int minute, int second, int ms) {
    final loc = location(zone);
    final wallAsUtc = DateTime.utc(year, month, day, hour, minute, second, ms).millisecondsSinceEpoch;
    // Offsets in effect around this wall time: probe ±36 h to catch the transition on either side.
    final before = loc.timeZone(wallAsUtc - 36 * 3600000).offset.inMilliseconds;
    final after = loc.timeZone(wallAsUtc + 36 * 3600000).offset.inMilliseconds;
    final atWall = loc.timeZone(wallAsUtc).offset.inMilliseconds;
    final candidates = <int>{before, atWall, after};
    final valid = <int>[];
    for (final off in candidates) {
      final instant = wallAsUtc - off;
      if (loc.timeZone(instant).offset.inMilliseconds == off) valid.add(instant);
    }
    valid.sort();
    final offsets = [before ~/ 60000, after ~/ 60000];
    if (valid.isEmpty) return WallResolution(WallKind.gap, const [], offsetsMinutes: offsets);
    if (valid.length > 1) return WallResolution(WallKind.overlap, valid, offsetsMinutes: offsets);
    return WallResolution(WallKind.normal, valid, offsetsMinutes: offsets);
  }

  static final _isoWall = RegExp(r'^(\d{4})-(\d{2})-(\d{2})(?:[T ](\d{2}):(\d{2})(?::(\d{2})(?:[.,](\d{1,9}))?)?)?$');
  static final _hasOffset = RegExp(r'(Z|z|[+-]\d{2}:?\d{2})$');

  /// Converts [input] to an instant. [zone] is the target zone and also the zone of an ISO wall time
  /// without an offset. [deviceZone] adds a "device local" view.
  static TimeConversion convert(TimeInput unit, String input, String zone, {String? deviceZone}) {
    final s = input.trim();
    if (s.isEmpty) throw const TimeError('Enter a timestamp or date.');
    final notes = <String>[];
    final alternatives = <DateTime>[];
    int ms;
    switch (unit) {
      case TimeInput.unixSeconds:
      case TimeInput.unixMillis:
        final r = Rational.tryParse(s);
        if (r == null || s.contains(',') || s.toLowerCase().contains('e')) throw TimeError('"$s" is not a number. Enter digits only (a leading "-" is allowed).');
        final scaled = unit == TimeInput.unixSeconds ? r * Rational.fromInt(1000) : r;
        if (!scaled.isExactAt(0)) notes.add('Sub-millisecond precision was truncated.');
        final v = BigInt.parse(scaled.toDecimalString(0, mode: RoundingMode.down));
        if (v.abs() > BigInt.from(_maxMs)) throw const TimeError('Out of range: dates must be within ±275,760 years of 1970.');
        ms = v.toInt();
      case TimeInput.iso8601:
        if (_hasOffset.hasMatch(s)) {
          final d = DateTime.tryParse(s);
          if (d == null) throw TimeError('"$s" is not a valid ISO 8601 date-time.');
          ms = d.millisecondsSinceEpoch;
          notes.add('The input has an explicit UTC offset, so it is one exact instant.');
        } else {
          final m = _isoWall.firstMatch(s);
          if (m == null) throw TimeError('"$s" is not a supported ISO 8601 value. Use e.g. 2026-03-29T02:30:00 or 2026-03-29T02:30:00Z.');
          int p(int g) => int.parse(m.group(g) ?? '0');
          final frac = (m.group(7) ?? '').padRight(3, '0').substring(0, 3);
          final y = p(1), mo = p(2), d = p(3), h = p(4), mi = p(5), sec = p(6);
          if (mo < 1 || mo > 12 || d < 1 || d > _daysIn(y, mo) || h > 23 || mi > 59 || sec > 59) throw TimeError('"$s" is not a real calendar date/time.');
          final res = resolveWall(zone, y, mo, d, h, mi, sec, int.parse(frac));
          switch (res.kind) {
            case WallKind.gap:
              final shift = (res.offsetsMinutes[1] - res.offsetsMinutes[0]).abs();
              throw TimeError('This local time does not exist in $zone: clocks jump forward by $shift min at a daylight-saving change (DST gap). Choose a time outside the gap.');
            case WallKind.overlap:
              ms = res.instants.first;
              alternatives.add(DateTime.fromMillisecondsSinceEpoch(res.instants.last, isUtc: true));
              notes.add('Ambiguous local time in $zone: it occurs twice because clocks go back (DST overlap). Showing the earlier occurrence; the later one is listed too.');
            case WallKind.normal:
              ms = res.instants.single;
              notes.add('No offset in the input: interpreted as wall-clock time in $zone.');
          }
        }
    }
    if (ms.abs() > _maxMs) throw const TimeError('Out of range.');
    final utc = DateTime.fromMillisecondsSinceEpoch(ms, isUtc: true);
    return TimeConversion(
      utc: utc,
      target: view(utc, zone),
      device: deviceZone == null || deviceZone == zone ? null : view(utc, deviceZone),
      notes: notes,
      alternatives: alternatives,
    );
  }

  static int _daysIn(int y, int m) => DateTime.utc(y, m + 1, 0).day;

  static String offsetLabel(Duration o) {
    final neg = o.isNegative;
    final a = o.abs();
    final h = a.inHours.toString().padLeft(2, '0');
    final m = (a.inMinutes % 60).toString().padLeft(2, '0');
    return '${neg ? '-' : '+'}$h:$m';
  }

  static String _two(int v) => v.toString().padLeft(2, '0');
  static String _year(int y) => y >= 0 && y <= 9999 ? y.toString().padLeft(4, '0') : (y < 0 ? '-${(-y).toString().padLeft(6, '0')}' : '+${y.toString().padLeft(6, '0')}');

  /// ISO 8601 with milliseconds and the zone's offset (`Z` for UTC).
  static String iso(ZoneView v, {bool zForUtc = true}) {
    final w = v.wall;
    final base = '${_year(w.year)}-${_two(w.month)}-${_two(w.day)}T${_two(w.hour)}:${_two(w.minute)}:${_two(w.second)}.${w.millisecond.toString().padLeft(3, '0')}';
    return v.offset == Duration.zero && zForUtc ? '${base}Z' : '$base${offsetLabel(v.offset)}';
  }

  static const _days = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
  static const _months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];

  /// RFC 7231 HTTP-date (always GMT).
  static String httpDate(DateTime utc) =>
      '${_days[utc.weekday - 1]}, ${_two(utc.day)} ${_months[utc.month - 1]} ${utc.year} ${_two(utc.hour)}:${_two(utc.minute)}:${_two(utc.second)} GMT';

  /// RFC 2822 (email) date in the zone.
  static String rfc2822(ZoneView v) {
    final w = v.wall;
    return '${_days[w.weekday - 1]}, ${_two(w.day)} ${_months[w.month - 1]} ${w.year} ${_two(w.hour)}:${_two(w.minute)}:${_two(w.second)} ${offsetLabel(v.offset).replaceAll(':', '')}';
  }

  static String weekday(DateTime wall) => const ['Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday', 'Sunday'][wall.weekday - 1];
}
