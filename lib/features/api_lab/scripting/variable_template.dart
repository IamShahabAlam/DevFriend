/// `{{name}}` placeholder resolution used by `pm.variables.replaceIn` (spec §9.5): recursive with cycle
/// detection (max depth 10), unresolved placeholders kept verbatim, and the required dynamic variables.
library;

import 'dart:math' as math;

/// Dynamic variables supported by `replaceIn` (spec §9.5). Others (e.g. `{{$randomEmail}}`) are left as-is.
const Set<String> supportedDynamicVariables = {r'$guid', r'$timestamp', r'$isoTimestamp', r'$randomInt', r'$randomUUID'};

final RegExp _placeholder = RegExp(r'\{\{([^{}]+?)\}\}');
final math.Random _secure = math.Random.secure();

/// Thrown when resolution would produce a value longer than the allowed maximum.
class TemplateTooLong implements Exception {
  const TemplateTooLong();
}

String _uuid() {
  final b = List<int>.generate(16, (_) => _secure.nextInt(256));
  b[6] = (b[6] & 0x0f) | 0x40;
  b[8] = (b[8] & 0x3f) | 0x80;
  final h = b.map((x) => x.toRadixString(16).padLeft(2, '0')).join();
  return '${h.substring(0, 8)}-${h.substring(8, 12)}-${h.substring(12, 16)}-${h.substring(16, 20)}-${h.substring(20)}';
}

/// Value of a supported dynamic variable, or null when [name] is not supported.
String? dynamicVariable(String name, {DateTime? now}) {
  final t = now ?? DateTime.now();
  switch (name) {
    case r'$guid':
    case r'$randomUUID':
      return _uuid();
    case r'$timestamp':
      return (t.millisecondsSinceEpoch ~/ 1000).toString();
    case r'$isoTimestamp':
      return t.toUtc().toIso8601String();
    case r'$randomInt':
      return _secure.nextInt(1001).toString();
  }
  return null;
}

/// Replaces `{{name}}` placeholders in [input] using [lookup]. Values are resolved recursively up to
/// depth 10; cycles and unknown names leave the placeholder untouched.
String replaceVariables(String input, String? Function(String name) lookup, {int maxLength = 1 << 22}) {
  final now = DateTime.now();
  String resolve(String s, int depth, List<String> stack) {
    if (depth > 10 || !s.contains('{{')) return s;
    final out = s.replaceAllMapped(_placeholder, (m) {
      final name = m.group(1)!;
      if (name.startsWith(r'$')) return dynamicVariable(name, now: now) ?? m.group(0)!;
      if (stack.contains(name)) return m.group(0)!;
      final v = lookup(name);
      if (v == null) return m.group(0)!;
      final r = resolve(v, depth + 1, [...stack, name]);
      if (r.length > maxLength) throw const TemplateTooLong();
      return r;
    });
    if (out.length > maxLength) throw const TemplateTooLong();
    return out;
  }

  return resolve(input, 0, const []);
}
