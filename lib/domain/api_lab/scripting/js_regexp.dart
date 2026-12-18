/// Mapping of JavaScript regular expressions onto Dart [RegExp] (which follows ECMAScript semantics).
library;

/// Validates [flags] and compiles [pattern]. Throws [FormatException] with a JS-style message.
RegExp compileJsRegExp(String pattern, String flags) {
  final seen = <String>{};
  for (final f in flags.split('')) {
    if (!const {'g', 'i', 'm', 's', 'u'}.contains(f)) {
      throw FormatException("Invalid flags supplied to RegExp constructor '$flags' (flag '$f' is not supported)");
    }
    if (!seen.add(f)) throw FormatException("Invalid flags supplied to RegExp constructor '$flags'");
  }
  try {
    return RegExp(
      pattern,
      caseSensitive: !flags.contains('i'),
      multiLine: flags.contains('m'),
      dotAll: flags.contains('s'),
      unicode: flags.contains('u'),
    );
  } on FormatException catch (e) {
    throw FormatException('Invalid regular expression: /$pattern/: ${e.message}');
  }
}
