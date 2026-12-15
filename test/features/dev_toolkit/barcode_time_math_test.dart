import 'package:barcode/barcode.dart';
import 'package:devfriend/features/dev_toolkit/logic/barcode_tools.dart';
import 'package:devfriend/features/dev_toolkit/logic/calc_tools.dart';
import 'package:devfriend/features/dev_toolkit/logic/rational.dart';
import 'package:devfriend/features/dev_toolkit/logic/time_tools.dart';
import 'package:devfriend/features/dev_toolkit/logic/units.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;

void main() {
  group('Barcodes (KIT-03) and QR (KIT-02)', () {
    test('GS1 check digits for EAN-13, EAN-8 and UPC-A', () {
      expect(BarcodeRules.gs1CheckDigit('590123412345'), 7);
      expect(BarcodeRules.gs1CheckDigit('400638133393'), 1);
      expect(BarcodeRules.gs1CheckDigit('9638507'), 4);
      expect(BarcodeRules.gs1CheckDigit('03600029145'), 2);
    });

    test('valid codes pass', () {
      for (final (f, v) in [(CodeFormat.ean13, '5901234123457'), (CodeFormat.ean13, '400-6381 333931'), (CodeFormat.ean8, '96385074'), (CodeFormat.upcA, '036000291452')]) {
        final r = BarcodeRules.validate(f, v);
        expect(r.valid, isTrue, reason: '$f $v: ${r.message}');
        expect(r.normalized, v.replaceAll(RegExp(r'[\s-]'), ''));
      }
    });

    test('wrong check digit, missing check digit, bad length and non-digits fail', () {
      final wrong = BarcodeRules.validate(CodeFormat.upcA, '036000291453');
      expect(wrong.valid, isFalse);
      expect(wrong.expectedCheckDigit, 2);
      expect(wrong.message, contains('should be 2'));
      final missing = BarcodeRules.validate(CodeFormat.ean8, '9638507');
      expect(missing.valid, isFalse);
      expect(missing.computedFull, '96385074');
      expect(BarcodeRules.validate(CodeFormat.ean13, '12345').message, contains('13 digits'));
      expect(BarcodeRules.validate(CodeFormat.ean13, '59012341234A7').valid, isFalse);
      expect(BarcodeRules.validate(CodeFormat.ean13, '').valid, isFalse);
    });

    test('Code 39 and Code 128 character sets', () {
      expect(BarcodeRules.validate(CodeFormat.code39, 'DEVFRIEND-042').valid, isTrue);
      final lower = BarcodeRules.validate(CodeFormat.code39, 'abc');
      expect(lower.valid, isFalse);
      expect(lower.message, contains('uppercase'));
      expect(BarcodeRules.validate(CodeFormat.code39, 'A*B').valid, isFalse);
      expect(BarcodeRules.validate(CodeFormat.code128, 'DF-2026/ITEM#42').valid, isTrue);
      expect(BarcodeRules.validate(CodeFormat.code128, 'café').valid, isFalse);
      expect(BarcodeRules.validate(CodeFormat.code128, 'x' * 81).valid, isFalse);
    });

    test('PNG renderers produce decodable black-on-white images', () {
      final qr = img.decodePng(CodeRenderer.qrPng('https://example.test/devfriend'))!;
      expect(qr.width, qr.height);
      expect(qr.getPixel(0, 0).r, 255); // quiet zone is white
      final bc = img.decodePng(CodeRenderer.barcodePng(CodeFormat.ean13, '5901234123457'))!;
      expect(bc.width, greaterThan(bc.height));
      var dark = 0;
      for (var x = 0; x < bc.width; x++) {
        if (bc.getPixel(x, bc.height ~/ 3).r == 0) dark++;
      }
      expect(dark, greaterThan(50));
    });

    test('QR capacity: valid and invalid samples', () {
      expect(Barcode.qrCode().isValid('DevFriend'), isTrue);
      expect(Barcode.qrCode(errorCorrectLevel: BarcodeQRCorrectionLevel.high).isValid('x' * 4000), isFalse);
    });
  });

  group('Date & timestamp (KIT-10)', () {
    setUpAll(TimeTools.ensureInitialized);

    test('seconds and milliseconds are distinct, explicit units', () {
      final s = TimeTools.convert(TimeInput.unixSeconds, '1700000000', 'UTC');
      final ms = TimeTools.convert(TimeInput.unixMillis, '1700000000000', 'UTC');
      expect(s.utc, DateTime.utc(2023, 11, 14, 22, 13, 20));
      expect(ms.utc, s.utc);
      expect(TimeTools.convert(TimeInput.unixMillis, '1700000000', 'UTC').utc, DateTime.utc(1970, 1, 20, 16, 13, 20));
      expect(TimeTools.convert(TimeInput.unixSeconds, '1700000000.5', 'UTC').millis, 1700000000500);
      expect(TimeTools.convert(TimeInput.unixSeconds, '-1', 'UTC').utc, DateTime.utc(1969, 12, 31, 23, 59, 59));
    });

    test('unit hints never change the chosen unit', () {
      expect(TimeTools.unitHint(TimeInput.unixSeconds, '1700000000000'), contains('milliseconds'));
      expect(TimeTools.unitHint(TimeInput.unixMillis, '1700000000'), contains('seconds'));
      expect(TimeTools.unitHint(TimeInput.unixSeconds, '1700000000'), isNull);
    });

    test('invalid input is rejected', () {
      expect(() => TimeTools.convert(TimeInput.unixSeconds, '', 'UTC'), throwsA(isA<TimeError>()));
      expect(() => TimeTools.convert(TimeInput.unixSeconds, 'abc', 'UTC'), throwsA(isA<TimeError>()));
      expect(() => TimeTools.convert(TimeInput.unixSeconds, '1e9', 'UTC'), throwsA(isA<TimeError>()));
      expect(() => TimeTools.convert(TimeInput.unixMillis, '9' * 20, 'UTC'), throwsA(isA<TimeError>()));
      expect(() => TimeTools.convert(TimeInput.iso8601, '2026-02-30T00:00:00', 'UTC'), throwsA(isA<TimeError>()));
      expect(() => TimeTools.convert(TimeInput.iso8601, 'yesterday', 'UTC'), throwsA(isA<TimeError>()));
      expect(() => TimeTools.location('Mars/Olympus'), throwsA(isA<TimeError>()));
    });

    test('ISO 8601 with offset is one instant; without offset it is wall time in the zone', () {
      final z = TimeTools.convert(TimeInput.iso8601, '2026-07-01T12:00:00+02:00', 'Asia/Tokyo');
      expect(z.utc, DateTime.utc(2026, 7, 1, 10));
      final wall = TimeTools.convert(TimeInput.iso8601, '2026-07-01T12:00:00', 'Asia/Tokyo');
      expect(wall.utc, DateTime.utc(2026, 7, 1, 3));
      expect(TimeTools.offsetLabel(wall.target.offset), '+09:00');
      expect(TimeTools.iso(wall.target), '2026-07-01T12:00:00.000+09:00');
      expect(TimeTools.iso(TimeTools.view(wall.utc, 'UTC')), '2026-07-01T03:00:00.000Z');
    });

    test('DST gap in Europe/London is reported, not shifted', () {
      // 2026-03-29: clocks jump from 01:00 GMT to 02:00 BST.
      expect(TimeTools.resolveWall('Europe/London', 2026, 3, 29, 1, 30, 0, 0).kind, WallKind.gap);
      expect(
        () => TimeTools.convert(TimeInput.iso8601, '2026-03-29T01:30:00', 'Europe/London'),
        throwsA(isA<TimeError>().having((e) => e.message, 'message', allOf(contains('does not exist'), contains('60 min')))),
      );
      final after = TimeTools.convert(TimeInput.iso8601, '2026-03-29T02:30:00', 'Europe/London');
      expect(after.utc, DateTime.utc(2026, 3, 29, 1, 30));
      expect(after.target.isDst, isTrue);
      expect(after.target.abbreviation, 'BST');
    });

    test('DST overlap in America/New_York lists both instants', () {
      // 2026-11-01: 01:30 happens at EDT (-4) and again at EST (-5).
      final r = TimeTools.convert(TimeInput.iso8601, '2026-11-01T01:30:00', 'America/New_York');
      expect(r.utc, DateTime.utc(2026, 11, 1, 5, 30));
      expect(r.alternatives.single, DateTime.utc(2026, 11, 1, 6, 30));
      expect(r.notes.first, startsWith('Ambiguous'));
      expect(TimeTools.view(r.alternatives.single, 'America/New_York').offset, const Duration(hours: -5));
    });

    test('device-zone view and text formats', () {
      final r = TimeTools.convert(TimeInput.unixSeconds, '784111777', 'UTC', deviceZone: 'Asia/Karachi');
      expect(r.device!.offset, const Duration(hours: 5));
      expect(TimeTools.httpDate(r.utc), 'Sun, 06 Nov 1994 08:49:37 GMT');
      expect(TimeTools.rfc2822(r.device!), 'Sun, 06 Nov 1994 13:49:37 +0500');
      expect(TimeTools.weekday(r.target.wall), 'Sunday');
    });
  });

  group('Exact decimal calculators (KIT-15)', () {
    Map<String, String> lines(CalcResult r) => {for (final l in r.lines) l.label: '${l.value}${l.suffix}'};

    test('rational arithmetic has no binary floating point error', () {
      expect(Rational.parse('0.1') + Rational.parse('0.2'), Rational.parse('0.3'));
      expect(Rational.parse('1,234.5'), Rational.fromInt(2469, 2));
      expect(Rational.tryParse('12,5'), isNull);
      expect(Rational.tryParse('abc'), isNull);
      expect(Rational.tryParse(''), isNull);
      expect(Rational.parse('1e3'), Rational.fromInt(1000));
      expect(() => Rational.one / Rational.zero, throwsA(isA<DivisionByZero>()));
    });

    test('rounding modes', () {
      final v = Rational.parse('2.345');
      expect(v.toDecimalString(2), '2.35');
      expect(v.toDecimalString(2, mode: RoundingMode.halfEven), '2.34');
      expect(Rational.parse('2.355').toDecimalString(2, mode: RoundingMode.halfEven), '2.36');
      expect(Rational.parse('2.349').toDecimalString(2, mode: RoundingMode.down), '2.34');
      expect(Rational.parse('2.341').toDecimalString(2, mode: RoundingMode.up), '2.35');
      expect((-v).toDecimalString(2), '-2.35');
      expect(Rational.parse('-0.001').toDecimalString(2), '0.00');
      expect(Rational.group('1234567.891'), '1,234,567.891');
    });

    test('tax exclusive and inclusive', () {
      expect(lines(Calculator.run(CalcOperation.addTax, '1000', '15')), {'Tax': '150.00', 'Gross (net + tax)': '1150.00', 'Net': '1000.00'});
      final odd = Calculator.run(CalcOperation.addTax, '19.99', '7.5');
      expect(lines(odd)['Tax'], '1.50');
      expect(lines(odd)['Gross (net + tax)'], '21.49');
      expect(odd.lines.first.exact, isFalse);
      expect(lines(Calculator.run(CalcOperation.extractTax, '1150', '15')), {'Net (before tax)': '1000.00', 'Tax included': '150.00', 'Gross': '1150.00'});
      expect(lines(Calculator.run(CalcOperation.extractTax, '100', '20', decimals: 4))['Net (before tax)'], '83.3333');
    });

    test('discount, discount rate, percentage change and percent-of', () {
      expect(lines(Calculator.run(CalcOperation.discount, '249.99', '20')), {'Discount amount': '50.00', 'Final price': '199.99'});
      expect(lines(Calculator.run(CalcOperation.discountRate, '80', '60')), {'Discount rate': '25.00%', 'Amount saved': '20.00'});
      expect(lines(Calculator.run(CalcOperation.percentChange, '120', '150'))['Change'], '25.00%');
      expect(lines(Calculator.run(CalcOperation.percentChange, '150', '120'))['Change'], '-20.00%');
      expect(lines(Calculator.run(CalcOperation.percentChange, '-50', '-25'))['Change'], '50.00%');
      expect(lines(Calculator.run(CalcOperation.percentOf, '640', '12.5'))['Result'], '80.00');
      expect(lines(Calculator.run(CalcOperation.ratio, '45', '180'))['A is this percent of B'], '25.00%');
      expect(lines(Calculator.run(CalcOperation.ratio, '1', '3', decimals: 3))['A is this percent of B'], '33.333%');
      expect(Calculator.run(CalcOperation.discount, '10', '150').note, contains('negative'));
    });

    test('invalid denominators and input are errors, not Infinity/NaN', () {
      expect(() => Calculator.run(CalcOperation.extractTax, '100', '-100'), throwsA(isA<CalcError>().having((e) => e.message, 'message', contains('division by zero'))));
      expect(() => Calculator.run(CalcOperation.discountRate, '0', '10'), throwsA(isA<CalcError>()));
      expect(() => Calculator.run(CalcOperation.percentChange, '0', '10'), throwsA(isA<CalcError>()));
      expect(() => Calculator.run(CalcOperation.ratio, '5', '0'), throwsA(isA<CalcError>()));
      expect(() => Calculator.run(CalcOperation.addTax, 'abc', '5'), throwsA(isA<CalcError>()));
      expect(() => Calculator.run(CalcOperation.addTax, '', '5'), throwsA(isA<CalcError>()));
      expect(() => Calculator.run(CalcOperation.addTax, '1', '5', decimals: 11), throwsA(isA<CalcError>()));
    });
  });

  group('Unit converter (KIT-16)', () {
    Rational conv(UnitCategory c, String from, String to, String v) => Units.convert(c, from, to, Rational.parse(v));

    test('digital storage: decimal vs binary', () {
      expect(conv(Units.storage, 'GB', 'GiB', '500'), Rational(BigInt.from(500000000000), BigInt.from(1073741824)));
      expect(conv(Units.storage, 'GB', 'GiB', '500').toTrimmedString(10), '465.6612873077');
      expect(conv(Units.storage, 'MiB', 'kB', '1'), Rational.parse('1048.576'));
      expect(conv(Units.storage, 'B', 'bit', '1'), Rational.fromInt(8));
    });

    test('length, speed and time use exact definitions', () {
      expect(conv(Units.length, 'mi', 'km', '1'), Rational.parse('1.609344'));
      expect(conv(Units.length, 'ft', 'in', '1'), Rational.fromInt(12));
      expect(conv(Units.speed, 'kn', 'km/h', '1'), Rational.parse('1.852'));
      expect(conv(Units.speed, 'm/s', 'km/h', '10'), Rational.fromInt(36));
      expect(conv(Units.time, 'h', 's', '1'), Rational.fromInt(3600));
      expect(conv(Units.time, 'wk', 'd', '2'), Rational.fromInt(14));
    });

    test('temperature is affine and bounded by absolute zero', () {
      expect(conv(Units.temperature, 'C', 'F', '100'), Rational.fromInt(212));
      expect(conv(Units.temperature, 'F', 'C', '-40'), Rational.fromInt(-40));
      expect(conv(Units.temperature, 'K', 'C', '0'), Rational.parse('-273.15'));
      expect(conv(Units.temperature, 'C', 'K', '25'), Rational.parse('298.15'));
      expect(() => conv(Units.temperature, 'C', 'F', '-300'), throwsArgumentError);
    });

    test('formulas are shown exactly', () {
      expect(Units.formula(Units.length, 'mi', 'km'), '1 mi = 1.609344 km');
      expect(Units.formula(Units.temperature, 'C', 'F'), '°F = °C × 9/5 + 32');
      expect(Units.formula(Units.length, 'in', 'mi'), contains('/'));
    });
  });
}
