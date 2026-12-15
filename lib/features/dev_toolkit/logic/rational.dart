/// Exact rational arithmetic on [BigInt] (no binary floating point anywhere), used by the
/// tax/discount/percentage calculators (KIT-15) and the unit converter (KIT-16).
///
/// Values are kept as a normalized fraction (denominator > 0, gcd 1). Rounding only happens when a
/// value is formatted with [Rational.toDecimalString], with an explicit [RoundingMode].
library;

enum RoundingMode {
  /// Ties away from zero (commercial rounding): 2.345 -> 2.35, -2.345 -> -2.35.
  halfUp('Half up (commercial)'),

  /// Ties to the even neighbour (banker's rounding): 2.345 -> 2.34, 2.355 -> 2.36.
  halfEven("Half even (banker's)"),

  /// Toward zero: 2.349 -> 2.34, -2.349 -> -2.34.
  down('Truncate (toward zero)'),

  /// Away from zero: 2.341 -> 2.35.
  up('Up (away from zero)');

  const RoundingMode(this.label);
  final String label;
}

class Rational implements Comparable<Rational> {
  Rational._(this.numerator, this.denominator);

  factory Rational(BigInt numerator, [BigInt? denominator]) {
    var n = numerator;
    var d = denominator ?? BigInt.one;
    if (d == BigInt.zero) throw const DivisionByZero();
    if (d.isNegative) {
      n = -n;
      d = -d;
    }
    final g = n.gcd(d);
    if (g > BigInt.one) {
      n = n ~/ g;
      d = d ~/ g;
    }
    return Rational._(n, d);
  }

  factory Rational.fromInt(int n, [int d = 1]) => Rational(BigInt.from(n), BigInt.from(d));

  static final Rational zero = Rational._(BigInt.zero, BigInt.one);
  static final Rational one = Rational._(BigInt.one, BigInt.one);
  static final Rational hundred = Rational._(BigInt.from(100), BigInt.one);

  final BigInt numerator;
  final BigInt denominator;

  static final RegExp _decimal = RegExp(r'^([+-])?(\d*)(?:\.(\d*))?(?:[eE]([+-]?\d{1,4}))?$');

  /// Parses a plain decimal literal such as `1000`, `-12.50`, `.5`, `1e3` or `1,234.5` (commas are
  /// treated as thousands separators only when they are well-formed). Returns null for anything else
  /// (including empty input, `NaN`, `Infinity` and locale decimal commas such as `12,5`).
  static Rational? tryParse(String input) {
    var s = input.trim().replaceAll(' ', '').replaceAll('_', '');
    if (s.isEmpty) return null;
    if (s.contains(',')) {
      if (!RegExp(r'^[+-]?\d{1,3}(,\d{3})+(\.\d*)?$').hasMatch(s)) return null;
      s = s.replaceAll(',', '');
    }
    final m = _decimal.firstMatch(s);
    if (m == null) return null;
    final intPart = m.group(2) ?? '';
    final frac = m.group(3) ?? '';
    if (intPart.isEmpty && frac.isEmpty) return null;
    final digits = '$intPart$frac';
    var n = BigInt.parse(digits.isEmpty ? '0' : digits);
    if (m.group(1) == '-') n = -n;
    var d = BigInt.from(10).pow(frac.length);
    final exp = int.parse(m.group(4) ?? '0');
    if (exp > 0) n *= BigInt.from(10).pow(exp);
    if (exp < 0) d *= BigInt.from(10).pow(-exp);
    return Rational(n, d);
  }

  static Rational parse(String input) {
    final r = tryParse(input);
    if (r == null) throw FormatException('Not a decimal number', input);
    return r;
  }

  bool get isZero => numerator == BigInt.zero;
  bool get isNegative => numerator.isNegative;
  bool get isInteger => denominator == BigInt.one;

  Rational operator +(Rational o) => Rational(numerator * o.denominator + o.numerator * denominator, denominator * o.denominator);
  Rational operator -(Rational o) => Rational(numerator * o.denominator - o.numerator * denominator, denominator * o.denominator);
  Rational operator *(Rational o) => Rational(numerator * o.numerator, denominator * o.denominator);

  /// Throws [DivisionByZero] when [o] is zero; callers turn that into a readable message.
  Rational operator /(Rational o) {
    if (o.isZero) throw const DivisionByZero();
    return Rational(numerator * o.denominator, denominator * o.numerator);
  }

  Rational operator -() => Rational._(-numerator, denominator);
  Rational abs() => isNegative ? -this : this;

  bool operator <(Rational o) => compareTo(o) < 0;
  bool operator >(Rational o) => compareTo(o) > 0;
  bool operator <=(Rational o) => compareTo(o) <= 0;
  bool operator >=(Rational o) => compareTo(o) >= 0;

  @override
  int compareTo(Rational o) => (numerator * o.denominator).compareTo(o.numerator * denominator);

  @override
  bool operator ==(Object other) => other is Rational && other.numerator == numerator && other.denominator == denominator;

  @override
  int get hashCode => Object.hash(numerator, denominator);

  /// Rounds to [places] decimals with [mode] and returns the result as a new exact value.
  Rational round(int places, {RoundingMode mode = RoundingMode.halfUp}) {
    final scale = BigInt.from(10).pow(places);
    return Rational(_roundedScaled(places, mode), scale);
  }

  BigInt _roundedScaled(int places, RoundingMode mode) {
    final scale = BigInt.from(10).pow(places);
    final scaled = numerator * scale; // value * 10^places = scaled / denominator
    final neg = scaled.isNegative;
    final a = scaled.abs();
    var q = a ~/ denominator;
    final r = a.remainder(denominator);
    if (r != BigInt.zero) {
      final twice = r * BigInt.two;
      final cmp = twice.compareTo(denominator);
      final bump = switch (mode) {
        RoundingMode.down => false,
        RoundingMode.up => true,
        RoundingMode.halfUp => cmp >= 0,
        RoundingMode.halfEven => cmp > 0 || (cmp == 0 && q.isOdd),
      };
      if (bump) q += BigInt.one;
    }
    return neg ? -q : q;
  }

  /// Fixed-point string with exactly [places] decimals (no grouping, `.` as separator). Negative
  /// zero is printed as `0`.
  String toDecimalString(int places, {RoundingMode mode = RoundingMode.halfUp}) {
    final q = _roundedScaled(places, mode);
    final neg = q.isNegative;
    var digits = q.abs().toString();
    if (places == 0) return '${neg ? '-' : ''}$digits';
    digits = digits.padLeft(places + 1, '0');
    final s = '${digits.substring(0, digits.length - places)}.${digits.substring(digits.length - places)}';
    return neg ? '-$s' : s;
  }

  /// Like [toDecimalString] but trims trailing zeros (and the dot), for converter output.
  String toTrimmedString(int maxPlaces, {RoundingMode mode = RoundingMode.halfUp}) {
    var s = toDecimalString(maxPlaces, mode: mode);
    if (s.contains('.')) {
      s = s.replaceFirst(RegExp(r'0+$'), '');
      if (s.endsWith('.')) s = s.substring(0, s.length - 1);
    }
    return s == '-0' ? '0' : s;
  }

  /// True when the decimal expansion terminates within [places] digits (no rounding happened).
  bool isExactAt(int places) => round(places, mode: RoundingMode.down) == this;

  /// Groups the integer part with [separator] for display (raw values stay ungrouped).
  static String group(String decimal, {String separator = ','}) {
    final neg = decimal.startsWith('-');
    final body = neg ? decimal.substring(1) : decimal;
    final dot = body.indexOf('.');
    final intPart = dot < 0 ? body : body.substring(0, dot);
    final rest = dot < 0 ? '' : body.substring(dot);
    final b = StringBuffer();
    for (var i = 0; i < intPart.length; i++) {
      if (i > 0 && (intPart.length - i) % 3 == 0) b.write(separator);
      b.write(intPart[i]);
    }
    return '${neg ? '-' : ''}$b$rest';
  }

  @override
  String toString() => isInteger ? '$numerator' : '$numerator/$denominator';
}

class DivisionByZero implements Exception {
  const DivisionByZero();
  @override
  String toString() => 'Division by zero';
}
