/// Bandwidth units, parsing, formatting and percentage-of-baseline math (spec §6.3).
///
/// All values are decimal network units stored as integer **kbps** (1 Mbps = 1,000 kbps).
/// `null` means *unlimited*; `0` means *block that direction*. These are never conflated.
library;

enum RateUnit {
  kbps('Kbps', 1),
  mbps('Mbps', 1000);

  const RateUnit(this.label, this.kbpsFactor);
  final String label;
  final int kbpsFactor;
}

/// Result of parsing user bandwidth input. Exactly one of [kbps] (with [error] == null) or [error] is meaningful.
class RateParse {
  const RateParse.ok(this.kbps) : error = null;
  const RateParse.fail(this.error) : kbps = null;
  final int? kbps;
  final String? error;
  bool get isValid => error == null;
}

class Bandwidth {
  Bandwidth._();

  /// Upper bound per direction (spec: 0 to 1,000 Mbps).
  static const int maxKbps = 1000000;

  /// Parses "1.5", "1.5 Mbps", "256kbps", "0". A unit suffix in the text overrides [unit].
  /// Returns an error for empty, non-numeric, negative or out-of-range input. "Unlimited" is not a
  /// number: it is chosen with its own control, so text like "unlimited" is rejected here.
  static RateParse parse(String text, RateUnit unit) {
    var s = text.trim().toLowerCase().replaceAll(',', '');
    if (s.isEmpty) return const RateParse.fail('Enter a value');
    var u = unit;
    final m = RegExp(r'^([0-9]*\.?[0-9]+)\s*(kbps|kbit/s|kb/s|k|mbps|mbit/s|mb/s|m)?$').firstMatch(s);
    if (m == null) {
      if (s.startsWith('-')) return const RateParse.fail('Must be 0 or more (0 blocks the direction)');
      return const RateParse.fail('Enter a number, e.g. 1.5');
    }
    final suffix = m.group(2);
    if (suffix != null) u = suffix.startsWith('k') ? RateUnit.kbps : RateUnit.mbps;
    final v = double.tryParse(m.group(1)!);
    if (v == null || !v.isFinite) return const RateParse.fail('Enter a number, e.g. 1.5');
    final kbps = (v * u.kbpsFactor).round();
    if (v > 0 && kbps == 0) return const RateParse.fail('Smallest non-zero value is 1 Kbps');
    if (kbps > maxKbps) return const RateParse.fail('Maximum is 1,000 Mbps');
    return RateParse.ok(kbps);
  }

  /// Human label: `null` → "Unlimited", `0` → "Blocked", otherwise Kbps below 1 Mbps, Mbps above.
  static String label(int? kbps, {bool unitSpace = true}) {
    if (kbps == null) return 'Unlimited';
    if (kbps == 0) return 'Blocked';
    return '${number(kbps)}${unitSpace ? ' ' : ''}${unitFor(kbps).label}';
  }

  /// The display unit for a value: Kbps below 1 Mbps, otherwise Mbps.
  static RateUnit unitFor(int kbps) => kbps < 1000 ? RateUnit.kbps : RateUnit.mbps;

  /// Numeric part in [unitFor] units with trailing zeros trimmed (1500 → "1.5", 256 → "256").
  static String number(int kbps, [RateUnit? unit]) {
    final u = unit ?? unitFor(kbps);
    return trim(kbps / u.kbpsFactor);
  }

  static String trim(double v, {int maxDecimals = 3}) {
    var s = v.toStringAsFixed(maxDecimals);
    if (s.contains('.')) s = s.replaceFirst(RegExp(r'0+$'), '').replaceFirst(RegExp(r'\.$'), '');
    return s;
  }

  /// Short "down/up" form used in session summaries: "1.5/0.5 Mbps", "256/128 Kbps", "Unlimited".
  static String pair(int? down, int? up) {
    if (down == null && up == null) return 'Unlimited';
    if (down == 0 && up == 0) return 'Blocked';
    final values = [down, up].whereType<int>().where((v) => v > 0);
    final unit = values.isNotEmpty && values.every((v) => v < 1000) ? RateUnit.kbps : RateUnit.mbps;
    String part(int? v) => v == null ? '∞' : (v == 0 ? '0' : number(v, unit));
    return '${part(down)}/${part(up)} ${unit.label}';
  }

  /// Percentage-of-baseline cap. 25% means 25% of the baseline *remains* (not a 25% reduction).
  /// Percent is clamped to 0-100; 0% blocks the direction.
  static int capFromPercent(int baselineKbps, double percent) {
    final p = percent.clamp(0, 100);
    return (baselineKbps * p / 100).round();
  }
}

/// Freshness of a stored baseline (spec §6.3: a user-visible 24 hours).
enum BaselineStatus { missing, fresh, stale, manual }

/// Snapshot of the last explicitly measured (or manually entered) normal throughput.
class SpeedBaseline {
  const SpeedBaseline({this.downKbps, this.upKbps, required this.measuredAt, this.manual = false, this.source});

  static const maxAge = Duration(hours: 24);

  final int? downKbps;
  final int? upKbps;
  final DateTime measuredAt; // UTC
  final bool manual; // entered by the user (labelled "Manual"), not measured
  final String? source; // e.g. "speed.cloudflare.com" or history record id

  BaselineStatus status(DateTime nowUtc) {
    if (downKbps == null && upKbps == null) return BaselineStatus.missing;
    if (manual) return BaselineStatus.manual;
    return nowUtc.difference(measuredAt) > maxAge ? BaselineStatus.stale : BaselineStatus.fresh;
  }

  /// Usable for percentage caps without further confirmation.
  bool usable(DateTime nowUtc) {
    final s = status(nowUtc);
    return s == BaselineStatus.fresh || s == BaselineStatus.manual;
  }

  /// Explicitly accept this (possibly stale) baseline as a Manual one.
  SpeedBaseline asManual() => SpeedBaseline(downKbps: downKbps, upKbps: upKbps, measuredAt: measuredAt, manual: true, source: source);

  Map<String, dynamic> toMap() => {
        'downKbps': downKbps,
        'upKbps': upKbps,
        'measuredAt': measuredAt.toUtc().toIso8601String(),
        'manual': manual,
        'source': source,
      };

  static SpeedBaseline? fromMap(Object? raw) {
    if (raw is! Map) return null;
    final at = DateTime.tryParse('${raw['measuredAt']}');
    if (at == null) return null;
    int? asInt(Object? v) => v is num && v >= 0 ? v.toInt() : null;
    final b = SpeedBaseline(downKbps: asInt(raw['downKbps']), upKbps: asInt(raw['upKbps']), measuredAt: at.toUtc(), manual: raw['manual'] == true, source: raw['source'] as String?);
    return b.downKbps == null && b.upKbps == null ? null : b;
  }
}
