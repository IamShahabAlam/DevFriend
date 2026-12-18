import 'dart:async';
import 'dart:isolate';

/// KIT-09 regex testing with Dart's `RegExp` (ECMAScript semantics). Matching runs in a separate
/// isolate that is killed after a timeout, so catastrophic backtracking can never freeze the UI.
class RegexFlags {
  const RegexFlags({this.global = true, this.caseInsensitive = false, this.multiLine = false, this.dotAll = false, this.unicode = false});
  final bool global;
  final bool caseInsensitive;
  final bool multiLine;
  final bool dotAll;
  final bool unicode;

  String get letters => '${global ? 'g' : ''}${caseInsensitive ? 'i' : ''}${multiLine ? 'm' : ''}${dotAll ? 's' : ''}${unicode ? 'u' : ''}';

  static RegexFlags fromLetters(String s) =>
      RegexFlags(global: s.contains('g'), caseInsensitive: s.contains('i'), multiLine: s.contains('m'), dotAll: s.contains('s'), unicode: s.contains('u'));

  RegexFlags copyWith({bool? global, bool? caseInsensitive, bool? multiLine, bool? dotAll, bool? unicode}) => RegexFlags(
        global: global ?? this.global,
        caseInsensitive: caseInsensitive ?? this.caseInsensitive,
        multiLine: multiLine ?? this.multiLine,
        dotAll: dotAll ?? this.dotAll,
        unicode: unicode ?? this.unicode,
      );
}

class RegexGroup {
  const RegexGroup(this.name, this.value);
  final String name; // "1", "2" or a named group
  final String? value; // null when the group did not participate
}

class RegexMatchInfo {
  const RegexMatchInfo(this.start, this.end, this.text, this.groups);
  final int start;
  final int end;
  final String text;
  final List<RegexGroup> groups;
}

class RegexRunResult {
  const RegexRunResult({
    this.matches = const [],
    this.totalMatches = 0,
    this.truncatedMatches = false,
    this.replaced,
    this.replacedTruncated = false,
    this.syntaxError,
    this.elapsedMs = 0,
  });
  final List<RegexMatchInfo> matches;
  final int totalMatches; // counted up to the cap
  final bool truncatedMatches;
  final String? replaced;
  final bool replacedTruncated;
  final String? syntaxError;
  final int elapsedMs;
}

class RegexTimeout implements Exception {
  const RegexTimeout(this.timeout);
  final Duration timeout;
  @override
  String toString() => 'Stopped after ${timeout.inMilliseconds} ms';
}

class RegexCancelled implements Exception {
  const RegexCancelled();
}

class RegexTools {
  RegexTools._();

  static const maxMatches = 1000;
  static const maxOutputChars = 200000;
  static const maxInputChars = 1000000;

  /// Synchronous core (used inside the isolate and directly by tests for well-behaved patterns).
  static RegexRunResult evaluate(String pattern, RegexFlags flags, String input, {String? replacement}) {
    final sw = Stopwatch()..start();
    RegExp re;
    try {
      re = RegExp(pattern, caseSensitive: !flags.caseInsensitive, multiLine: flags.multiLine, dotAll: flags.dotAll, unicode: flags.unicode);
      re.hasMatch(''); // force compilation so syntax errors surface here
    } on FormatException catch (e) {
      return RegexRunResult(syntaxError: e.message);
    }
    final matches = <RegexMatchInfo>[];
    var total = 0;
    var truncated = false;
    for (final m in re.allMatches(input)) {
      total++;
      if (matches.length < maxMatches) {
        final groups = <RegexGroup>[];
        for (var g = 1; g <= m.groupCount; g++) {
          groups.add(RegexGroup('$g', m.group(g)));
        }
        for (final n in m.groupNames) {
          groups.add(RegexGroup(n, m.namedGroup(n)));
        }
        matches.add(RegexMatchInfo(m.start, m.end, m.group(0)!, groups));
      } else {
        truncated = true;
        break;
      }
      if (!flags.global) break;
    }
    String? replaced;
    var replacedTruncated = false;
    if (replacement != null) {
      final b = StringBuffer();
      var last = 0;
      for (final m in re.allMatches(input)) {
        b.write(input.substring(last, m.start));
        b.write(expandReplacement(replacement, m));
        last = m.end;
        if (b.length > maxOutputChars) break;
        if (!flags.global) break;
      }
      if (b.length <= maxOutputChars) b.write(input.substring(last));
      var out = b.toString();
      if (out.length > maxOutputChars) {
        out = out.substring(0, maxOutputChars);
        replacedTruncated = true;
      }
      replaced = out;
    }
    return RegexRunResult(matches: matches, totalMatches: total, truncatedMatches: truncated, replaced: replaced, replacedTruncated: replacedTruncated, elapsedMs: sw.elapsedMilliseconds);
  }

  /// ECMAScript `String.prototype.replace` substitutions: `$$`, `$&`, `` $` ``, `$'`, `$1`..`$99`, `$<name>`.
  static String expandReplacement(String template, RegExpMatch m) {
    final b = StringBuffer();
    final input = m.input;
    for (var i = 0; i < template.length; i++) {
      final c = template[i];
      if (c != r'$' || i + 1 >= template.length) {
        b.write(c);
        continue;
      }
      final n = template[i + 1];
      if (n == r'$') {
        b.write(r'$');
        i++;
      } else if (n == '&') {
        b.write(m.group(0));
        i++;
      } else if (n == '`') {
        b.write(input.substring(0, m.start));
        i++;
      } else if (n == "'") {
        b.write(input.substring(m.end));
        i++;
      } else if (n == '<') {
        final close = template.indexOf('>', i + 2);
        final name = close < 0 ? null : template.substring(i + 2, close);
        if (name != null && m.groupNames.contains(name)) {
          b.write(m.namedGroup(name) ?? '');
          i = close;
        } else {
          b.write(c);
        }
      } else if (RegExp(r'\d').hasMatch(n)) {
        // Prefer a two-digit group if it exists.
        final two = i + 2 < template.length && RegExp(r'\d').hasMatch(template[i + 2]) ? int.parse(template.substring(i + 1, i + 3)) : null;
        if (two != null && two >= 1 && two <= m.groupCount) {
          b.write(m.group(two) ?? '');
          i += 2;
        } else {
          final one = int.parse(n);
          if (one >= 1 && one <= m.groupCount) {
            b.write(m.group(one) ?? '');
            i++;
          } else {
            b.write(c);
          }
        }
      } else {
        b.write(c);
      }
    }
    return b.toString();
  }
}

/// One regex evaluation in its own isolate, with timeout and explicit cancel (isolate kill).
class RegexJob {
  RegexJob._(this._isolate, this._port, this._result);

  final Isolate _isolate;
  final ReceivePort _port;
  final Completer<RegexRunResult> _result;

  Future<RegexRunResult> get result => _result.future;

  static Future<RegexJob> start(String pattern, RegexFlags flags, String input, {String? replacement, Duration timeout = const Duration(seconds: 2)}) async {
    final port = ReceivePort();
    final completer = Completer<RegexRunResult>();
    final iso = await Isolate.spawn(_entry, [port.sendPort, pattern, flags.letters, input, replacement], onExit: port.sendPort, onError: port.sendPort);
    final job = RegexJob._(iso, port, completer);
    final timer = Timer(timeout, () => job._abort(RegexTimeout(timeout)));
    port.listen((msg) {
      timer.cancel();
      if (msg is _Result) {
        job._complete(msg.toResult());
      } else if (msg is List && msg.length == 2) {
        job._abort(StateError('${msg[0]}'));
      } else {
        job._abort(const RegexCancelled());
      }
    });
    return job;
  }

  void cancel() => _abort(const RegexCancelled());

  void _complete(RegexRunResult r) {
    if (_result.isCompleted) return;
    _result.complete(r);
    _port.close();
  }

  void _abort(Object error) {
    if (_result.isCompleted) return;
    _isolate.kill(priority: Isolate.immediate);
    _port.close();
    _result.completeError(error);
  }

  static void _entry(List<Object?> args) {
    final send = args[0] as SendPort;
    final r = RegexTools.evaluate(args[1] as String, RegexFlags.fromLetters(args[2] as String), args[3] as String, replacement: args[4] as String?);
    send.send(_Result.from(r));
  }
}

/// Sendable snapshot (plain lists/strings) of a [RegexRunResult].
class _Result {
  _Result(this.matches, this.total, this.truncated, this.replaced, this.replacedTruncated, this.syntaxError, this.elapsed);
  factory _Result.from(RegexRunResult r) => _Result(
        [for (final m in r.matches) [m.start, m.end, m.text, [for (final g in m.groups) [g.name, g.value]]]],
        r.totalMatches,
        r.truncatedMatches,
        r.replaced,
        r.replacedTruncated,
        r.syntaxError,
        r.elapsedMs,
      );
  final List<List<Object?>> matches;
  final int total;
  final bool truncated;
  final String? replaced;
  final bool replacedTruncated;
  final String? syntaxError;
  final int elapsed;

  RegexRunResult toResult() => RegexRunResult(
        matches: [
          for (final m in matches)
            RegexMatchInfo(m[0] as int, m[1] as int, m[2] as String, [for (final g in (m[3] as List)) RegexGroup((g as List)[0] as String, g[1] as String?)]),
        ],
        totalMatches: total,
        truncatedMatches: truncated,
        replaced: replaced,
        replacedTruncated: replacedTruncated,
        syntaxError: syntaxError,
        elapsedMs: elapsed,
      );
}
