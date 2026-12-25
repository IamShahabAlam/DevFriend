/// One variable resolver for preview and send (spec §9.5). Pure Dart.
///
/// Precedence, lowest to highest: global < collection < environment < runner data < local. Within one scope a
/// device-local value of a variable shared from Postman replaces only that scope's value of that key.
/// `{{name}}` references are resolved recursively (max depth 10) with cycle detection. Missing, disabled,
/// empty and secret-without-value are distinguished. Dynamic variables are generated once per
/// [ResolutionContext] (one request resolution), not on display refresh.
library;

import 'dart:math';

import '../../app/utils/custom_functions/ids.dart';
import 'model.dart';

enum VarScope { global, collection, environment, data, local }

String varScopeLabel(VarScope s) => switch (s) {
      VarScope.global => 'Globals',
      VarScope.collection => 'Collection',
      VarScope.environment => 'Environment',
      VarScope.data => 'Runner data',
      VarScope.local => 'Local',
    };

/// One candidate value of a variable in one scope.
class VarValue {
  const VarValue(this.value, {this.enabled = true, this.secret = false, this.secretMissing = false, this.noValue = false, this.local = false});
  final String value;
  final bool enabled;
  final bool secret;
  final bool secretMissing;

  /// The source has a null or absent value and no local value is set: never resolved as an empty string.
  final bool noValue;

  /// The value is this device's local value for the key (the shared value underneath is unchanged).
  final bool local;
}

/// Status of one `{{name}}` reference.
enum VarStatus {
  resolved,

  /// Resolved to an intentionally empty string.
  empty,

  /// No scope defines the name.
  missing,

  /// Defined only by disabled entries.
  disabled,

  /// A secret entry without a stored value.
  secretMissing,

  /// Defined with a null or absent value (e.g. a Postman vault or desktop-only value) and no local value.
  noValue,

  /// Part of a reference cycle.
  cycle,

  /// Nested deeper than [VariableResolver.maxDepth].
  tooDeep,

  /// `{{$name}}` that is not a supported dynamic variable.
  unsupportedDynamic,

  /// A supported dynamic variable.
  dynamic,
}

bool varStatusBlocks(VarStatus s) => const {VarStatus.missing, VarStatus.disabled, VarStatus.secretMissing, VarStatus.noValue, VarStatus.cycle, VarStatus.tooDeep, VarStatus.unsupportedDynamic}.contains(s);

String varStatusLabel(VarStatus s) => switch (s) {
      VarStatus.resolved => 'Resolved',
      VarStatus.empty => 'Empty string',
      VarStatus.missing => 'Missing',
      VarStatus.disabled => 'Disabled',
      VarStatus.secretMissing => 'Secret value missing',
      VarStatus.noValue => 'No value (set a local value)',
      VarStatus.cycle => 'Reference cycle',
      VarStatus.tooDeep => 'Nested too deep',
      VarStatus.unsupportedDynamic => 'Unsupported dynamic variable',
      VarStatus.dynamic => 'Dynamic',
    };

class VarUse {
  const VarUse({required this.name, required this.status, this.scope, this.secret = false, this.value, this.local = false});
  final String name;
  final VarStatus status;
  final VarScope? scope;
  final bool secret;

  /// Resolved from this device's local value of the scope's key.
  final bool local;

  /// The resolved value (never shown unmasked for secrets).
  final String? value;

  bool get blocks => varStatusBlocks(status);
  String get displayValue => value == null ? '' : (secret ? secretHint(value!) : value!);
}

/// The variable scopes of one request resolution plus its dynamic-variable cache.
class ResolutionContext {
  ResolutionContext({
    Map<String, VarValue>? globals,
    Map<String, VarValue>? collection,
    Map<String, VarValue>? environment,
    Map<String, VarValue>? data,
    Map<String, VarValue>? local,
    DateTime? now,
    Random? random,
  })  : scopes = {
          VarScope.global: globals ?? {},
          VarScope.collection: collection ?? {},
          VarScope.environment: environment ?? {},
          VarScope.data: data ?? {},
          VarScope.local: local ?? {},
        },
        now = (now ?? DateTime.now()).toUtc(),
        random = random ?? Random.secure();

  /// Builds scopes from stored entries. Later duplicates of an enabled key win within a scope (and the
  /// duplicate is reported by [duplicateKeys]).
  factory ResolutionContext.fromEntries({
    List<VariableEntry> globals = const [],
    List<VariableEntry> collection = const [],
    List<VariableEntry> environment = const [],
    Map<String, String> data = const {},
    Map<String, String> local = const {},
    DateTime? now,
    Random? random,
  }) =>
      ResolutionContext(
        globals: entriesToScope(globals),
        collection: entriesToScope(collection),
        environment: entriesToScope(environment),
        data: data.map((k, v) => MapEntry(k, VarValue(v))),
        local: local.map((k, v) => MapEntry(k, VarValue(v))),
        now: now,
        random: random,
      );

  final Map<VarScope, Map<String, VarValue>> scopes;
  final DateTime now;
  final Random random;
  final Map<String, String> _dynamicCache = {};

  /// Plain string views of the enabled values (for the script runtime).
  Map<String, String> plain(VarScope s) => {
        for (final e in scopes[s]!.entries)
          if (e.value.enabled && !e.value.secretMissing && !e.value.noValue) e.key: e.value.value,
      };
}

Map<String, VarValue> entriesToScope(List<VariableEntry> entries) {
  final out = <String, VarValue>{};
  for (final e in entries) {
    // References are trimmed, so keys are too: a mobile keyboard adds a space after an accepted suggestion.
    final key = e.key.trim();
    if (key.isEmpty) continue;
    final existing = out[key];
    // An enabled entry beats a disabled one regardless of order; among enabled entries the last wins.
    if (existing != null && existing.enabled && !e.enabled) continue;
    final local = e.localValue;
    out[key] = local != null
        ? VarValue(local, enabled: e.enabled, secret: e.secret, local: true)
        : VarValue(e.value, enabled: e.enabled, secret: e.secret, secretMissing: e.secret && e.secretMissing, noValue: !(e.secret && e.secretMissing) && ValueKind.hasNoValue(e.valueKind));
  }
  return out;
}

/// Keys that appear more than once among enabled entries of one scope.
List<String> duplicateKeys(List<VariableEntry> entries) {
  final seen = <String>{};
  final dup = <String>{};
  for (final e in entries.where((e) => e.enabled && e.key.trim().isNotEmpty)) {
    if (!seen.add(e.key.trim())) dup.add(e.key.trim());
  }
  return dup.toList();
}

/// Supported dynamic variables (documented subset; the full Postman catalogue is not claimed).
const Set<String> supportedDynamicVariables = {r'$guid', r'$timestamp', r'$isoTimestamp', r'$randomInt', r'$randomUUID'};

class ResolvedText {
  const ResolvedText(this.text, this.uses);
  final String text;
  final List<VarUse> uses;
  bool get blocked => uses.any((u) => u.blocks);
}

final RegExp _refRe = RegExp(r'\{\{([^{}]+?)\}\}');

class VariableResolver {
  VariableResolver(this.context);

  static const int maxDepth = 10;

  final ResolutionContext context;

  /// Every reference seen by this resolver (for preflight). Keyed by name; the most severe status wins.
  final Map<String, VarUse> uses = {};

  /// Resolves all references in [input]. Unresolvable references are left literally in the output.
  ResolvedText resolve(String input) {
    if (!input.contains('{{')) return ResolvedText(input, const []);
    final local = <VarUse>[];
    final out = _resolve(input, 0, <String>[], local);
    for (final u in local) {
      final prev = uses[u.name];
      if (prev == null || (!prev.blocks && u.blocks)) uses[u.name] = u;
    }
    return ResolvedText(out, local);
  }

  String _resolve(String input, int depth, List<String> stack, List<VarUse> sink) {
    return input.replaceAllMapped(_refRe, (m) {
      final raw = m.group(1)!;
      final name = raw.trim();
      if (name.startsWith(r'$')) {
        final v = _dynamic(name);
        sink.add(VarUse(name: name, status: v == null ? VarStatus.unsupportedDynamic : VarStatus.dynamic, value: v));
        return v ?? m.group(0)!;
      }
      if (stack.contains(name)) {
        sink.add(VarUse(name: name, status: VarStatus.cycle));
        return m.group(0)!;
      }
      if (depth >= maxDepth) {
        sink.add(VarUse(name: name, status: VarStatus.tooDeep));
        return m.group(0)!;
      }
      final hit = lookup(name);
      if (hit == null) {
        sink.add(VarUse(name: name, status: VarStatus.missing));
        return m.group(0)!;
      }
      final (scope, value) = hit;
      if (!value.enabled) {
        sink.add(VarUse(name: name, status: VarStatus.disabled, scope: scope, secret: value.secret));
        return m.group(0)!;
      }
      if (value.secretMissing) {
        sink.add(VarUse(name: name, status: VarStatus.secretMissing, scope: scope, secret: true));
        return m.group(0)!;
      }
      if (value.noValue) {
        sink.add(VarUse(name: name, status: VarStatus.noValue, scope: scope, secret: value.secret));
        return m.group(0)!;
      }
      final nested = value.value.contains('{{') ? _resolve(value.value, depth + 1, [...stack, name], sink) : value.value;
      sink.add(VarUse(name: name, status: nested.isEmpty ? VarStatus.empty : VarStatus.resolved, scope: scope, secret: value.secret, value: nested, local: value.local));
      return nested;
    });
  }

  /// Highest-precedence scope defining [name]: an enabled entry anywhere beats disabled ones; when only
  /// disabled entries exist, the highest disabled one is reported.
  (VarScope, VarValue)? lookup(String name) {
    (VarScope, VarValue)? disabled;
    for (final s in VarScope.values.reversed) {
      final v = context.scopes[s]![name];
      if (v == null) continue;
      if (v.enabled) return (s, v);
      disabled ??= (s, v);
    }
    return disabled;
  }

  String? _dynamic(String name) {
    if (!supportedDynamicVariables.contains(name)) return null;
    return context._dynamicCache.putIfAbsent(name, () {
      final r = context.random;
      return switch (name) {
        r'$guid' || r'$randomUUID' => Ids.uuid(),
        r'$timestamp' => (context.now.millisecondsSinceEpoch ~/ 1000).toString(),
        r'$isoTimestamp' => context.now.toIso8601String(),
        r'$randomInt' => r.nextInt(1001).toString(),
        _ => '',
      };
    });
  }

  /// Names referenced in [input] (without resolving).
  static List<String> referencedNames(String input) => [for (final m in _refRe.allMatches(input)) m.group(1)!.trim()];
}
