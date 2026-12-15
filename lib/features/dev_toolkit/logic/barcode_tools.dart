import 'dart:typed_data';

import 'package:barcode/barcode.dart';
import 'package:image/image.dart' as img;

/// KIT-02/KIT-03: symbology rules (length, charset, check digit), and an offscreen PNG renderer that
/// draws the `barcode` package's bar/module geometry with `package:image` (no widget screenshot needed).
enum CodeFormat {
  ean13('EAN-13'),
  ean8('EAN-8'),
  upcA('UPC-A'),
  code128('Code 128'),
  code39('Code 39');

  const CodeFormat(this.label);
  final String label;

  bool get numericWithCheckDigit => this == ean13 || this == ean8 || this == upcA;
  int? get fullLength => switch (this) {
        CodeFormat.ean13 => 13,
        CodeFormat.ean8 => 8,
        CodeFormat.upcA => 12,
        _ => null,
      };

  Barcode get barcode => switch (this) {
        CodeFormat.ean13 => Barcode.ean13(),
        CodeFormat.ean8 => Barcode.ean8(),
        CodeFormat.upcA => Barcode.upcA(),
        CodeFormat.code128 => Barcode.code128(),
        CodeFormat.code39 => Barcode.code39(),
      };
}

class BarcodeCheck {
  const BarcodeCheck({required this.valid, required this.message, this.normalized, this.checkDigit, this.expectedCheckDigit, this.computedFull});
  final bool valid;
  final String message;
  final String? normalized; // value to encode when valid
  final int? checkDigit; // digit present in the input
  final int? expectedCheckDigit;
  final String? computedFull; // input + computed check digit when a digit was missing
}

class BarcodeRules {
  BarcodeRules._();

  static const maxLength = 80;
  static const code39Charset = '0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ-. \$/+%';

  /// GS1 mod-10 check digit for the data digits (without the check digit). Weights 3,1,3,... from the
  /// rightmost data digit; works for EAN-13 (12 data digits), EAN-8 (7) and UPC-A (11).
  static int gs1CheckDigit(String dataDigits) {
    var sum = 0;
    for (var i = 0; i < dataDigits.length; i++) {
      final d = dataDigits.codeUnitAt(dataDigits.length - 1 - i) - 0x30;
      sum += d * (i.isEven ? 3 : 1);
    }
    return (10 - sum % 10) % 10;
  }

  static BarcodeCheck validate(CodeFormat f, String input) {
    final v = f.numericWithCheckDigit ? input.replaceAll(RegExp(r'[\s-]'), '') : input;
    if (v.isEmpty) return const BarcodeCheck(valid: false, message: 'Enter a value.');
    if (f.numericWithCheckDigit) {
      if (!RegExp(r'^\d+$').hasMatch(v)) return BarcodeCheck(valid: false, message: '${f.label} accepts digits only.');
      final full = f.fullLength!;
      if (v.length == full - 1) {
        final cd = gs1CheckDigit(v);
        return BarcodeCheck(
          valid: false,
          message: 'Check digit missing: the complete ${f.label} code is $v$cd.',
          expectedCheckDigit: cd,
          computedFull: '$v$cd',
        );
      }
      if (v.length != full) return BarcodeCheck(valid: false, message: '${f.label} needs $full digits (${full - 1} + check digit); this has ${v.length}.');
      final data = v.substring(0, full - 1);
      final given = v.codeUnitAt(full - 1) - 0x30;
      final expected = gs1CheckDigit(data);
      if (given != expected) {
        return BarcodeCheck(valid: false, message: 'Check digit is $given but should be $expected.', checkDigit: given, expectedCheckDigit: expected, computedFull: '$data$expected');
      }
      return BarcodeCheck(valid: true, message: 'Valid ${f.label}: length and check digit are correct.', normalized: v, checkDigit: given, expectedCheckDigit: expected);
    }
    if (v.length > maxLength) return BarcodeCheck(valid: false, message: 'Keep ${f.label} values to $maxLength characters or fewer.');
    if (f == CodeFormat.code39) {
      for (var i = 0; i < v.length; i++) {
        if (!code39Charset.contains(v[i])) {
          final hint = v[i].toUpperCase() != v[i] && code39Charset.contains(v[i].toUpperCase()) ? ' (use uppercase)' : '';
          return BarcodeCheck(valid: false, message: "Code 39 cannot encode '${v[i]}' at position ${i + 1}$hint. Allowed: 0-9, A-Z, space and - . \$ / + %");
        }
      }
      return BarcodeCheck(valid: true, message: 'Valid Code 39 content (${v.length} characters; no mandatory check digit).', normalized: v);
    }
    // Code 128: ASCII 0-127 (sets A/B/C chosen automatically by the encoder).
    for (var i = 0; i < v.length; i++) {
      if (v.codeUnitAt(i) > 127) return BarcodeCheck(valid: false, message: "Code 128 encodes ASCII only; '${v[i]}' at position ${i + 1} is not ASCII.");
    }
    if (!f.barcode.isValid(v)) return const BarcodeCheck(valid: false, message: 'This value cannot be encoded as Code 128.');
    return BarcodeCheck(valid: true, message: 'Valid Code 128 content (${v.length} characters; the mod-103 check symbol is added automatically).', normalized: v);
  }
}

/// Renders a QR code or 1D barcode to PNG bytes. Pure Dart, safe to call in an isolate.
class CodeRenderer {
  CodeRenderer._();

  static Uint8List qrPng(String data, {BarcodeQRCorrectionLevel level = BarcodeQRCorrectionLevel.medium, int size = 768, int quietModules = 4}) {
    final bc = Barcode.qrCode(errorCorrectLevel: level);
    // First pass at unit size to learn the module count, so modules land on whole pixels.
    final probe = bc.make(data, width: 1000, height: 1000).whereType<BarcodeBar>().toList();
    var minW = double.infinity;
    for (final b in probe) {
      if (b.black && b.width < minW) minW = b.width;
    }
    final modules = minW.isFinite ? (1000 / minW).round() : 21;
    final px = (size / (modules + quietModules * 2)).floor().clamp(1, 1000);
    final inner = px * modules;
    final total = inner + px * quietModules * 2;
    final image = img.Image(width: total, height: total, numChannels: 3);
    img.fill(image, color: img.ColorRgb8(255, 255, 255));
    final off = px * quietModules;
    for (final e in bc.make(data, width: inner.toDouble(), height: inner.toDouble()).whereType<BarcodeBar>()) {
      if (!e.black) continue;
      img.fillRect(image,
          x1: off + e.left.round(), y1: off + e.top.round(), x2: off + (e.left + e.width).round() - 1, y2: off + (e.top + e.height).round() - 1, color: img.ColorRgb8(0, 0, 0));
    }
    return img.encodePng(image);
  }

  static Uint8List barcodePng(CodeFormat f, String data, {int moduleWidth = 3, int height = 240}) {
    final bc = f.barcode;
    // Unit-width probe to get the number of modules.
    final probe = bc.make(data, width: 10000, height: 100).whereType<BarcodeBar>().toList();
    var minW = double.infinity;
    var maxRight = 0.0;
    for (final b in probe) {
      if (b.width < minW) minW = b.width;
      if (b.left + b.width > maxRight) maxRight = b.left + b.width;
    }
    final modules = minW.isFinite ? (maxRight / minW).round() : 100;
    final quiet = 10 * moduleWidth;
    final barsWidth = modules * moduleWidth;
    const textH = 40;
    final w = barsWidth + quiet * 2;
    final h = height + textH + 20;
    final image = img.Image(width: w, height: h, numChannels: 3);
    img.fill(image, color: img.ColorRgb8(255, 255, 255));
    for (final e in bc.make(data, width: barsWidth.toDouble(), height: height.toDouble(), drawText: true, fontHeight: 24, textPadding: 4)) {
      if (e is BarcodeBar && e.black) {
        img.fillRect(image,
            x1: quiet + e.left.round(), y1: 10 + e.top.round(), x2: quiet + (e.left + e.width).round() - 1, y2: 10 + (e.top + e.height).round() - 1, color: img.ColorRgb8(0, 0, 0));
      } else if (e is BarcodeText) {
        final font = img.arial24;
        final textW = e.text.length * 13;
        final x = switch (e.align) {
          BarcodeTextAlign.left => quiet + e.left.round(),
          BarcodeTextAlign.right => quiet + (e.left + e.width).round() - textW,
          BarcodeTextAlign.center => quiet + (e.left + e.width / 2).round() - textW ~/ 2,
        };
        img.drawString(image, e.text, font: font, x: x, y: 10 + e.top.round() + 4, color: img.ColorRgb8(0, 0, 0));
      }
    }
    return img.encodePng(image);
  }
}
