import 'dart:convert';
import 'dart:typed_data';

/// KIT-04 Base64 (RFC 4648 §4 standard and §5 URL-safe alphabets) with explicit validation.
/// Encoding is not encryption: the UI says so.
class Base64Error implements Exception {
  const Base64Error(this.message, {this.position});
  final String message;
  final int? position; // 0-based index into the input
  @override
  String toString() => position == null ? message : '$message (character ${position! + 1})';
}

class Base64Tools {
  Base64Tools._();

  static String encode(List<int> bytes, {bool urlSafe = false, bool padding = true}) {
    var s = urlSafe ? base64Url.encode(bytes) : base64.encode(bytes);
    if (!padding) s = s.replaceAll('=', '');
    return s;
  }

  static String encodeText(String text, {bool urlSafe = false, bool padding = true}) => encode(utf8.encode(text), urlSafe: urlSafe, padding: padding);

  /// Strict decode. Whitespace (line breaks from MIME/PEM wrapping) is ignored. Missing padding is
  /// accepted unless [requirePadding]. Mixing alphabets or invalid characters is reported with the
  /// position of the first offending character; data is never "repaired".
  static Uint8List decode(String input, {bool urlSafe = false, bool requirePadding = false}) {
    final b = StringBuffer();
    final positions = <int>[];
    for (var i = 0; i < input.length; i++) {
      final c = input[i];
      if (c == ' ' || c == '\n' || c == '\r' || c == '\t') continue;
      b.write(c);
      positions.add(i);
    }
    final s = b.toString();
    if (s.isEmpty) throw const Base64Error('Input is empty');
    final alphabet = urlSafe ? RegExp(r'[A-Za-z0-9\-_]') : RegExp(r'[A-Za-z0-9+/]');
    var padStart = s.length;
    for (var i = 0; i < s.length; i++) {
      final c = s[i];
      if (c == '=') {
        padStart = i;
        break;
      }
      if (!alphabet.hasMatch(c)) {
        final other = urlSafe ? (c == '+' || c == '/') : (c == '-' || c == '_');
        throw Base64Error(
          other
              ? "'$c' belongs to the ${urlSafe ? 'standard' : 'URL-safe'} alphabet. Switch the variant to decode it."
              : "Invalid character '${_show(c)}'",
          position: positions[i],
        );
      }
    }
    final pad = s.length - padStart;
    for (var i = padStart; i < s.length; i++) {
      if (s[i] != '=') throw Base64Error('Data after padding "="', position: positions[i]);
    }
    if (pad > 2) throw Base64Error('Too much padding (${pad}x "=")', position: positions[padStart]);
    final dataLen = padStart;
    if (dataLen % 4 == 1) throw const Base64Error('Invalid length: one character too many or too few (a Base64 group cannot have a single character)');
    if (pad > 0 && (dataLen + pad) % 4 != 0) throw Base64Error('Incorrect padding for this length', position: positions[padStart]);
    if (requirePadding && dataLen % 4 != 0 && pad == 0) throw const Base64Error('Padding "=" is required but missing');
    final core = s.substring(0, dataLen);
    final padded = core.padRight((core.length + 3) ~/ 4 * 4, '=');
    try {
      return urlSafe ? base64Url.decode(padded) : base64.decode(padded);
    } on FormatException catch (e) {
      throw Base64Error('Not valid Base64: ${e.message}');
    }
  }

  /// Returns the UTF-8 text, or null when the bytes are not valid UTF-8 (binary data).
  static String? tryUtf8(List<int> bytes) {
    try {
      return utf8.decode(bytes);
    } on FormatException {
      return null;
    }
  }

  static String hexPreview(List<int> bytes, {int max = 64}) {
    final shown = bytes.take(max).map((b) => b.toRadixString(16).padLeft(2, '0')).join(' ');
    return bytes.length > max ? '$shown …' : shown;
  }

  static String _show(String c) {
    final code = c.codeUnitAt(0);
    return code < 0x20 || code > 0x7e ? 'U+${code.toRadixString(16).padLeft(4, '0').toUpperCase()}' : c;
  }
}

/// KIT-05 percent-encoding (RFC 3986) with explicit component vs full-URL modes.
class UrlError implements Exception {
  const UrlError(this.message, {this.position});
  final String message;
  final int? position;
  @override
  String toString() => position == null ? message : '$message (character ${position! + 1})';
}

enum UrlMode {
  encodeComponent('Encode component'),
  decodeComponent('Decode component'),
  encodeFull('Encode full URL'),
  decodeFull('Decode full URL');

  const UrlMode(this.label);
  final String label;
  bool get encode => this == encodeComponent || this == encodeFull;
  bool get full => this == encodeFull || this == decodeFull;
}

class UrlTools {
  UrlTools._();

  static const _unreserved = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~';
  static const _reserved = ":/?#[]@!\$&'()*+,;=";

  static String _hexByte(int b) => '%${b.toRadixString(16).padLeft(2, '0').toUpperCase()}';

  /// Encodes everything except RFC 3986 unreserved characters (UTF-8 bytes). With [spaceAsPlus],
  /// spaces become `+` (HTML form encoding, application/x-www-form-urlencoded).
  static String encodeComponent(String s, {bool spaceAsPlus = false}) {
    final b = StringBuffer();
    for (final rune in s.runes) {
      final ch = String.fromCharCode(rune);
      if (rune < 0x80 && _unreserved.contains(ch)) {
        b.write(ch);
      } else if (rune == 0x20 && spaceAsPlus) {
        b.write('+');
      } else {
        for (final byte in utf8.encode(ch)) {
          b.write(_hexByte(byte));
        }
      }
    }
    return b.toString();
  }

  /// Encodes characters that are not allowed anywhere in a URL while keeping its structure
  /// (reserved delimiters and existing valid `%XX` escapes are left untouched).
  static String encodeFull(String s) {
    final b = StringBuffer();
    final runes = s.runes.toList();
    for (var i = 0; i < runes.length; i++) {
      final r = runes[i];
      final ch = String.fromCharCode(r);
      if (r < 0x80 && (_unreserved.contains(ch) || _reserved.contains(ch))) {
        b.write(ch);
      } else if (r == 0x25 && i + 2 < runes.length && _isHex(runes[i + 1]) && _isHex(runes[i + 2])) {
        b.write('%');
      } else {
        for (final byte in utf8.encode(ch)) {
          b.write(_hexByte(byte));
        }
      }
    }
    return b.toString();
  }

  /// Strict decode: malformed `%` sequences and invalid UTF-8 are errors, never guessed.
  /// In full-URL mode, escapes of reserved delimiters (e.g. `%2F`, `%3F`) stay encoded so the URL keeps
  /// its meaning.
  static String decode(String s, {bool full = false, bool plusAsSpace = false}) {
    final out = <int>[];
    final units = s.codeUnits;
    var i = 0;
    while (i < s.length) {
      final c = units[i];
      if (c == 0x25) {
        if (i + 2 >= s.length) throw UrlError('Incomplete percent escape "${s.substring(i)}"', position: i);
        if (!_isHex(units[i + 1]) || !_isHex(units[i + 2])) throw UrlError('Invalid percent escape "${s.substring(i, i + 3)}"', position: i);
        final byte = int.parse(s.substring(i + 1, i + 3), radix: 16);
        if (full && byte < 0x80 && _reserved.contains(String.fromCharCode(byte))) {
          out.addAll(utf8.encode(s.substring(i, i + 3).toUpperCase()));
        } else {
          out.add(byte);
        }
        i += 3;
      } else if (c == 0x2B && plusAsSpace) {
        out.add(0x20);
        i++;
      } else {
        // Copy the run of literal (possibly non-ASCII) characters as UTF-8.
        var j = i;
        while (j < s.length && units[j] != 0x25 && !(plusAsSpace && units[j] == 0x2B)) {
          j++;
        }
        out.addAll(utf8.encode(s.substring(i, j)));
        i = j;
      }
    }
    try {
      return utf8.decode(out);
    } on FormatException {
      throw const UrlError('The decoded bytes are not valid UTF-8 (the text may use another character encoding)');
    }
  }

  static bool _isHex(int c) => (c >= 0x30 && c <= 0x39) || (c >= 0x41 && c <= 0x46) || (c >= 0x61 && c <= 0x66);

  static String run(UrlMode mode, String input, {bool spaceAsPlus = false}) => switch (mode) {
        UrlMode.encodeComponent => encodeComponent(input, spaceAsPlus: spaceAsPlus),
        UrlMode.decodeComponent => decode(input, plusAsSpace: spaceAsPlus),
        UrlMode.encodeFull => encodeFull(input),
        UrlMode.decodeFull => decode(input, full: true),
      };

  /// Structured preview of a full URL (scheme, host, port, path, query parameters), or null.
  static List<(String, String)>? parts(String url) {
    final u = Uri.tryParse(url.trim());
    if (u == null || !u.hasScheme) return null;
    final rows = <(String, String)>[('Scheme', u.scheme)];
    if (u.hasAuthority) {
      if (u.userInfo.isNotEmpty) rows.add(('User info', u.userInfo));
      rows.add(('Host', u.host));
      if (u.hasPort) rows.add(('Port', '${u.port}'));
    }
    if (u.path.isNotEmpty) rows.add(('Path', u.path));
    if (u.hasQuery) {
      try {
        for (final e in u.queryParametersAll.entries) {
          for (final v in e.value) {
            rows.add(('Query: ${e.key}', v));
          }
        }
      } catch (_) {
        rows.add(('Query', u.query));
      }
    }
    if (u.hasFragment) rows.add(('Fragment', u.fragment));
    return rows;
  }
}
