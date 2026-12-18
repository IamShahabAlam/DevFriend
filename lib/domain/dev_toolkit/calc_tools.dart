import 'rational.dart';

/// KIT-15 calculators. All math is exact ([Rational]); rounding is applied once per displayed value,
/// with an explicit [RoundingMode] and number of decimals (default 2). Currency-independent.
enum CalcOperation {
  addTax('Add tax', 'Net amount', 'Tax rate (%)'),
  extractTax('Extract inclusive tax', 'Gross amount (tax included)', 'Tax rate (%)'),
  discount('Apply discount', 'Original price', 'Discount (%)'),
  discountRate('Discount rate from prices', 'Original price', 'Sale price'),
  percentChange('Percentage change', 'From (old value)', 'To (new value)'),
  percentOf('Percentage of amount', 'Amount', 'Percentage (%)'),
  ratio('What percent is A of B', 'A (part)', 'B (whole)');

  const CalcOperation(this.label, this.firstLabel, this.secondLabel);
  final String label;
  final String firstLabel;
  final String secondLabel;
}

class CalcLine {
  const CalcLine(this.label, this.value, {this.exact = true, this.primary = false, this.suffix = ''});
  final String label;
  final String value; // already rounded, plain decimal string
  final bool exact; // false when rounding changed the value
  final bool primary;
  final String suffix; // e.g. '%'
}

class CalcResult {
  const CalcResult(this.lines, {this.formula = '', this.note});
  final List<CalcLine> lines;
  final String formula;
  final String? note;

  String asText() => [for (final l in lines) '${l.label}: ${l.value}${l.suffix}${l.exact ? '' : ' (rounded)'}', if (formula.isNotEmpty) 'Formula: $formula'].join('\n');
}

class CalcError implements Exception {
  const CalcError(this.message);
  final String message;
  @override
  String toString() => message;
}

class Calculator {
  Calculator._();

  static CalcResult run(CalcOperation op, String first, String second, {int decimals = 2, RoundingMode mode = RoundingMode.halfUp}) {
    if (decimals < 0 || decimals > 10) throw const CalcError('Decimals must be between 0 and 10.');
    final a = Rational.tryParse(first);
    final b = Rational.tryParse(second);
    if (first.trim().isEmpty || second.trim().isEmpty) throw const CalcError('Enter both values.');
    if (a == null) throw CalcError('"${first.trim()}" is not a number. Use digits and "." for decimals.');
    if (b == null) throw CalcError('"${second.trim()}" is not a number. Use digits and "." for decimals.');

    CalcLine line(String label, Rational v, {bool primary = false, String suffix = ''}) =>
        CalcLine(label, v.toDecimalString(decimals, mode: mode), exact: v.isExactAt(decimals), primary: primary, suffix: suffix);

    final h = Rational.hundred;
    switch (op) {
      case CalcOperation.addTax:
        // Tax is rounded once; gross = net + rounded tax so the parts always add up.
        final tax = (a * b / h).round(decimals, mode: mode);
        final exactTax = a * b / h;
        return CalcResult([
          CalcLine('Tax', tax.toDecimalString(decimals, mode: mode), exact: exactTax.isExactAt(decimals)),
          CalcLine('Gross (net + tax)', (a + tax).toDecimalString(decimals, mode: mode), exact: exactTax.isExactAt(decimals) && a.isExactAt(decimals), primary: true),
          line('Net', a),
        ], formula: 'tax = net × rate ÷ 100; gross = net + tax');
      case CalcOperation.extractTax:
        final denom = h + b;
        if (denom.isZero) throw const CalcError('A tax rate of -100% has no inclusive amount (division by zero).');
        final net = (a * h / denom).round(decimals, mode: mode);
        final exactNet = a * h / denom;
        return CalcResult([
          CalcLine('Net (before tax)', net.toDecimalString(decimals, mode: mode), exact: exactNet.isExactAt(decimals), primary: true),
          CalcLine('Tax included', (a - net).toDecimalString(decimals, mode: mode), exact: exactNet.isExactAt(decimals) && a.isExactAt(decimals)),
          line('Gross', a),
        ], formula: 'net = gross × 100 ÷ (100 + rate); tax = gross − net');
      case CalcOperation.discount:
        final exactDisc = a * b / h;
        final disc = exactDisc.round(decimals, mode: mode);
        return CalcResult([
          CalcLine('Discount amount', disc.toDecimalString(decimals, mode: mode), exact: exactDisc.isExactAt(decimals)),
          CalcLine('Final price', (a - disc).toDecimalString(decimals, mode: mode), exact: exactDisc.isExactAt(decimals) && a.isExactAt(decimals), primary: true),
        ], formula: 'discount = price × rate ÷ 100; final = price − discount', note: b > h ? 'The discount is more than 100%: the final price is negative.' : null);
      case CalcOperation.discountRate:
        if (a.isZero) throw const CalcError('The original price is 0, so a discount rate is undefined (division by zero).');
        final saved = a - b;
        return CalcResult([
          line('Discount rate', saved / a * h, primary: true, suffix: '%'),
          line('Amount saved', saved),
        ], formula: 'rate = (original − sale) ÷ original × 100', note: saved.isNegative ? 'The sale price is higher than the original: this is a price increase.' : null);
      case CalcOperation.percentChange:
        if (a.isZero) throw const CalcError('The old value is 0, so a percentage change is undefined (division by zero).');
        final diff = b - a;
        return CalcResult([
          line('Change', diff / a.abs() * h, primary: true, suffix: '%'),
          line('Difference', diff),
        ], formula: 'change = (new − old) ÷ |old| × 100');
      case CalcOperation.percentOf:
        return CalcResult([line('Result', a * b / h, primary: true)], formula: 'result = amount × percentage ÷ 100');
      case CalcOperation.ratio:
        if (b.isZero) throw const CalcError('B is 0, so the ratio is undefined (division by zero).');
        return CalcResult([line('A is this percent of B', a / b * h, primary: true, suffix: '%')], formula: 'percent = A ÷ B × 100');
    }
  }
}
