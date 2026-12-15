import 'package:flutter_test/flutter_test.dart';

import 'package:devfriend/features/ui_inspector/logic/color_math.dart';

void main() {
  group('Colour parsing and conversion', () {
    test('parses hex forms and normalizes to upper-case #RRGGBB', () {
      expect(ColorMath.normalizeHex('#2563eb'), '#2563EB');
      expect(ColorMath.normalizeHex('2563EB'), '#2563EB');
      expect(ColorMath.normalizeHex('  #abc '), '#AABBCC');
      expect(ColorMath.parse('#11223380')!.a, 0x80);
      expect(ColorMath.normalizeHex('#11223380'), '#112233');
    });

    test('parses rgb()/rgba()/hsl() and rejects invalid input', () {
      expect(ColorMath.parse('rgb(37, 99, 235)')!.hex, '#2563EB');
      expect(ColorMath.parse('rgba(0,0,0,0.5)')!.a, 128);
      expect(ColorMath.parse('hsl(0, 100%, 50%)')!.hex, '#FF0000');
      expect(ColorMath.parse('hsl(120, 100%, 25%)')!.hex, '#008000');
      for (final bad in ['', '#12', '#12345', 'rgb(256,0,0)', 'blue', '#GGGGGG', 'hsl(10, 120%, 50%)', 'rgba(0,0,0,2)']) {
        expect(ColorMath.parse(bad), isNull, reason: bad);
      }
    });

    test('RGB / HSL known values', () {
      final h = ColorMath.toHsl(const Rgb(37, 99, 235));
      expect(h.h, closeTo(221.2, 0.1));
      expect(h.s, closeTo(0.832, 0.001));
      expect(h.l, closeTo(0.533, 0.001));
      expect(const Rgb(255, 255, 255).hsl.display, 'hsl(0, 0%, 100%)');
      expect(const Rgb(0, 0, 255).hsl.display, 'hsl(240, 100%, 50%)');
    });

    test('HEX -> RGB -> HSL -> RGB -> HEX round-trips exactly', () {
      for (var r = 0; r < 256; r += 15) {
        for (var g = 0; g < 256; g += 17) {
          for (var b = 0; b < 256; b += 5) {
            final c = Rgb(r, g, b);
            final back = ColorMath.fromHsl(c.hsl);
            expect(back.hex, c.hex);
            expect(ColorMath.parse(c.hex), c);
          }
        }
      }
    });

    test('ARGB packing is positive and reversible', () {
      const c = Rgb(1, 2, 3);
      expect(c.argb, 0xFF010203);
      expect(c.argb, greaterThan(0));
      expect(Rgb.fromArgb(0xFF010203), c);
    });
  });

  group('WCAG contrast', () {
    const black = Rgb(0, 0, 0), white = Rgb(255, 255, 255);

    test('black on white is exactly 21:1 and same colours are 1:1', () {
      expect(Wcag.luminance(white), 1.0);
      expect(Wcag.luminance(black), 0.0);
      expect(Wcag.ratio(black, white), closeTo(21, 1e-12));
      expect(Wcag.evaluate(black, white).display, '21:1');
      expect(Wcag.ratio(white, black), Wcag.ratio(black, white));
      expect(Wcag.evaluate(const Rgb(120, 30, 200), const Rgb(120, 30, 200)).display, '1:1');
    });

    test('reference values (WebAIM)', () {
      // #767676 on white is the darkest grey passing AA at 4.54:1; #777777 fails at 4.48:1.
      final pass = Wcag.evaluate(const Rgb(0x76, 0x76, 0x76), white);
      final fail = Wcag.evaluate(const Rgb(0x77, 0x77, 0x77), white);
      expect(pass.ratio, closeTo(4.54, 0.005));
      expect(pass.aaNormal, isTrue);
      expect(fail.ratio, closeTo(4.48, 0.005));
      expect(fail.aaNormal, isFalse);
      expect(fail.aaLarge, isTrue);
      // #2563EB on white = 5.17:1
      expect(Wcag.ratio(const Rgb(0x25, 0x63, 0xEB), white), closeTo(5.17, 0.01));
      // Pure red on white = 4.0:1
      expect(Wcag.ratio(const Rgb(255, 0, 0), white), closeTo(3.998, 0.001));
    });

    test('thresholds and truncated display', () {
      const r = ContrastResult(4.4999);
      expect(r.aaNormal, isFalse);
      expect(r.display, '4.49:1');
      const r2 = ContrastResult(7.0);
      expect(r2.aaaNormal, isTrue);
      expect(r2.aaaLarge, isTrue);
      expect(r2.nonText, isTrue);
      const r3 = ContrastResult(2.99);
      expect(r3.aaLarge, isFalse);
      expect(r3.nonText, isFalse);
    });

    test('translucent foreground is composited over the background', () {
      final r = Wcag.evaluate(const Rgb(0, 0, 0, 0), white);
      expect(r.display, '1:1');
    });
  });
}
