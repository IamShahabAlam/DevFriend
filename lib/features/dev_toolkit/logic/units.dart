import 'rational.dart';

/// KIT-16 unit converter with exact factors (international definitions), computed with [Rational].
class UnitDef {
  const UnitDef(this.id, this.label, this.factorNum, [this.factorDen = 1]);
  final String id; // stable id for persistence
  final String label;
  // Size of one unit expressed in the category's base unit, as an exact fraction.
  final int factorNum;
  final int factorDen;

  Rational get factor => Rational(BigInt.from(factorNum), BigInt.from(factorDen));
}

class UnitCategory {
  const UnitCategory(this.id, this.label, this.base, this.units, {this.affine = false});
  final String id;
  final String label;
  final String base;
  final List<UnitDef> units;
  final bool affine; // temperature: offset-based, handled separately

  UnitDef unit(String id) => units.firstWhere((u) => u.id == id, orElse: () => units.first);
}

class Units {
  Units._();

  static const storage = UnitCategory('storage', 'Digital storage', 'byte', [
    UnitDef('bit', 'bit (b)', 1, 8),
    UnitDef('B', 'byte (B)', 1),
    UnitDef('kB', 'kilobyte (kB, 1000 B)', 1000),
    UnitDef('MB', 'megabyte (MB, 1000² B)', 1000000),
    UnitDef('GB', 'gigabyte (GB, 1000³ B)', 1000000000),
    UnitDef('TB', 'terabyte (TB, 1000⁴ B)', 1000000000000),
    UnitDef('KiB', 'kibibyte (KiB, 1024 B)', 1024),
    UnitDef('MiB', 'mebibyte (MiB, 1024² B)', 1048576),
    UnitDef('GiB', 'gibibyte (GiB, 1024³ B)', 1073741824),
    UnitDef('TiB', 'tebibyte (TiB, 1024⁴ B)', 1099511627776),
  ]);

  // Base: millimetre (so every factor is an integer or a simple fraction).
  static const length = UnitCategory('length', 'Length', 'millimetre', [
    UnitDef('mm', 'millimetre (mm)', 1),
    UnitDef('cm', 'centimetre (cm)', 10),
    UnitDef('m', 'metre (m)', 1000),
    UnitDef('km', 'kilometre (km)', 1000000),
    UnitDef('in', 'inch (in, 25.4 mm)', 254, 10),
    UnitDef('ft', 'foot (ft, 0.3048 m)', 3048, 10),
    UnitDef('yd', 'yard (yd, 0.9144 m)', 9144, 10),
    UnitDef('mi', 'mile (mi, 1609.344 m)', 1609344),
    UnitDef('nmi', 'nautical mile (1852 m)', 1852000),
  ]);

  // Base: metre per hour.
  static const speed = UnitCategory('speed', 'Speed', 'metre per hour', [
    UnitDef('m/s', 'metre per second (m/s)', 3600),
    UnitDef('km/h', 'kilometre per hour (km/h)', 1000),
    UnitDef('mph', 'mile per hour (mph)', 1609344, 1000),
    UnitDef('kn', 'knot (kn, 1852 m/h)', 1852),
    UnitDef('ft/s', 'foot per second (ft/s)', 3048 * 3600, 10000),
  ]);

  static const temperature = UnitCategory('temperature', 'Temperature', 'kelvin', [
    UnitDef('C', 'degree Celsius (°C)', 1),
    UnitDef('F', 'degree Fahrenheit (°F)', 1),
    UnitDef('K', 'kelvin (K)', 1),
  ], affine: true);

  // Base: millisecond.
  static const time = UnitCategory('time', 'Time', 'millisecond', [
    UnitDef('ms', 'millisecond (ms)', 1),
    UnitDef('s', 'second (s)', 1000),
    UnitDef('min', 'minute (min)', 60000),
    UnitDef('h', 'hour (h)', 3600000),
    UnitDef('d', 'day (24 h)', 86400000),
    UnitDef('wk', 'week (7 days)', 604800000),
  ]);

  static const categories = [storage, length, speed, temperature, time];

  static UnitCategory category(String id) => categories.firstWhere((c) => c.id == id, orElse: () => storage);

  /// Exact conversion. Throws [FormatException] for non-numeric input and [ArgumentError] for a
  /// temperature below absolute zero.
  static Rational convert(UnitCategory c, String fromId, String toId, Rational value) {
    if (c.affine) return _temperature(fromId, toId, value);
    return value * c.unit(fromId).factor / c.unit(toId).factor;
  }

  static final _kelvinOffset = Rational.parse('273.15');
  static final _nineFifths = Rational.fromInt(9, 5);
  static final _thirtyTwo = Rational.fromInt(32);

  static Rational _temperature(String from, String to, Rational v) {
    final k = switch (from) {
      'C' => v + _kelvinOffset,
      'F' => (v - _thirtyTwo) / _nineFifths + _kelvinOffset,
      _ => v,
    };
    if (k.isNegative) throw ArgumentError('Below absolute zero (0 K).');
    return switch (to) {
      'C' => k - _kelvinOffset,
      'F' => (k - _kelvinOffset) * _nineFifths + _thirtyTwo,
      _ => k,
    };
  }

  /// Human-readable exact formula for the selected pair.
  static String formula(UnitCategory c, String fromId, String toId) {
    if (c.affine) {
      return switch ((fromId, toId)) {
        ('C', 'F') => '°F = °C × 9/5 + 32',
        ('F', 'C') => '°C = (°F − 32) × 5/9',
        ('C', 'K') => 'K = °C + 273.15',
        ('K', 'C') => '°C = K − 273.15',
        ('F', 'K') => 'K = (°F − 32) × 5/9 + 273.15',
        ('K', 'F') => '°F = (K − 273.15) × 9/5 + 32',
        _ => 'Same unit',
      };
    }
    final ratio = c.unit(fromId).factor / c.unit(toId).factor;
    final asDecimal = ratio.isExactAt(12) ? ratio.toTrimmedString(12) : '${ratio.numerator}/${ratio.denominator}';
    return '1 $fromId = $asDecimal $toId';
  }
}
