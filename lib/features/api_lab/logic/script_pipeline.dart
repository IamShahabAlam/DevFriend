/// Script orchestration around a send (spec §9.8), coded only against the `scripting/script_api.dart`
/// contract. Order: collection pre-request -> ancestor folders outer-to-inner -> request pre-request ->
/// resolve/send -> collection post-response -> ancestor folders post-response -> request post-response.
///
/// Each script runs on a snapshot of the scopes; its [ScriptChanges] are committed only when the outcome
/// is [ScriptOutcome.completed], otherwise that script's stage is rolled back. Nothing is reported as a
/// success that did not run.
library;

import '../scripting/script_api.dart';
import 'model.dart';

typedef ScriptRunnerFn = Future<ScriptRunResult> Function(String source, ScriptStage stage, ScriptContext context, {ScriptLimits limits});

class ScriptUnit {
  const ScriptUnit({required this.where, required this.ownerKind, required this.event});

  /// Human location: "Collection Shop API", "Folder Users", "Request".
  final String where;
  final String ownerKind;
  final ApiEvent event;

  ScriptStage get stage => event.isPreRequest ? ScriptStage.preRequest : ScriptStage.postResponse;
}

/// Enabled scripts with code for [stage], in execution order.
List<ScriptUnit> scriptsFor(ScriptStage stage, ApiRequest request, List<ApiFolder> foldersOuterToInner, ApiCollection? collection) {
  final listen = stage == ScriptStage.preRequest ? ScriptListen.preRequest : ScriptListen.test;
  bool ok(ApiEvent e) => e.listen == listen && !e.disabled && e.hasCode;
  return [
    if (collection != null)
      for (final e in collection.events.where(ok)) ScriptUnit(where: 'Collection ${collection.name}', ownerKind: 'collection', event: e),
    for (final f in foldersOuterToInner)
      for (final e in f.events.where(ok)) ScriptUnit(where: 'Folder ${f.name}', ownerKind: 'folder', event: e),
    for (final e in request.events.where(ok)) ScriptUnit(where: 'Request', ownerKind: 'request', event: e),
  ];
}

/// Static compatibility of every script around a request (no execution).
class ScriptGate {
  ScriptGate({required this.units, required this.analyses, required this.consent});
  final List<ScriptUnit> units;
  final List<ScriptAnalysis> analyses;

  /// Explicit consent for this collection (or standalone request).
  final bool consent;

  bool get hasScripts => units.isNotEmpty;
  bool get allSupported => analyses.every((a) => a.supported);
  List<(ScriptUnit, ScriptAnalysis)> get unsupported => [
        for (var i = 0; i < units.length; i++)
          if (!analyses[i].supported) (units[i], analyses[i]),
      ];

  /// Sending requires the explicit "Send without scripts" acknowledgement.
  bool get needsAcknowledgement => hasScripts && (!consent || !allSupported);

  String get reason {
    if (!hasScripts) return '';
    if (!consent) {
      return '${units.length} script${units.length == 1 ? '' : 's'} around this request ${units.length == 1 ? 'is' : 'are'} disabled for this collection. They may set variables or auth, so the request can behave differently than in Postman.';
    }
    final n = unsupported.length;
    return '$n script${n == 1 ? '' : 's'} cannot run in DevFriend (${unsupported.map((u) => u.$2.syntaxError ?? u.$2.unsupportedApis.join(', ')).toSet().take(3).join('; ')}).';
  }
}

ScriptGate analyzeScriptGate({required ScriptEngine engine, required ApiRequest request, required List<ApiFolder> folders, ApiCollection? collection}) {
  final units = [...scriptsFor(ScriptStage.preRequest, request, folders, collection), ...scriptsFor(ScriptStage.postResponse, request, folders, collection)];
  final analyses = <ScriptAnalysis>[];
  for (final u in units) {
    try {
      analyses.add(engine.analyze(u.event.source));
    } catch (e) {
      analyses.add(ScriptAnalysis(parses: false, syntaxError: 'Analysis failed: $e'));
    }
  }
  return ScriptGate(units: units, analyses: analyses, consent: collection?.scriptsEnabled ?? request.scriptsEnabled);
}

class ScriptUnitResult {
  const ScriptUnitResult({required this.unit, required this.result, required this.committed, this.changedKeys = const []});
  final ScriptUnit unit;
  final ScriptRunResult result;

  /// The script's variable changes were committed (only when it completed).
  final bool committed;

  /// `scope.key` names changed by this script (values never included).
  final List<String> changedKeys;
}

String scriptOutcomeLabel(ScriptOutcome o) => switch (o) {
      ScriptOutcome.completed => 'Completed',
      ScriptOutcome.syntaxError => 'Syntax error',
      ScriptOutcome.runtimeError => 'Runtime error',
      ScriptOutcome.timeout => 'Timed out',
      ScriptOutcome.resourceLimit => 'Resource limit exceeded',
      ScriptOutcome.unsupported => 'Unsupported',
    };

/// Working scopes for one request execution. Persistent-scope changes that were committed are collected in
/// [globalChanges] / [collectionChanges] / [environmentChanges] for the caller to persist.
class ScriptSession {
  ScriptSession({
    required Map<String, String> globals,
    required Map<String, String> collection,
    required Map<String, String> environment,
    Map<String, String> data = const {},
    Map<String, String>? local,
    this.secretKeys = const {},
    required this.runner,
    this.limits = const ScriptLimits(),
  })  : globals = {...globals},
        collection = {...collection},
        environment = {...environment},
        data = Map.unmodifiable(data),
        local = {...?local};

  final Map<String, String> globals;
  final Map<String, String> collection;
  final Map<String, String> environment;
  final Map<String, String> data;
  final Map<String, String> local;
  final Set<String> secretKeys;
  final ScriptRunnerFn runner;
  final ScriptLimits limits;

  final Map<String, String?> globalChanges = {};
  final Map<String, String?> collectionChanges = {};
  final Map<String, String?> environmentChanges = {};
  final List<ScriptUnitResult> results = [];

  /// Runs [units] in order. For the pre-request stage, the first script that does not complete stops the
  /// stage (returns false: the request must not be sent with a half-applied pre-request state). Post-response
  /// scripts are independent: every one runs and errors are reported per script.
  Future<bool> runStage(ScriptStage stage, List<ScriptUnit> units, ScriptRequest request, {ScriptResponse? response, bool Function()? isCancelled}) async {
    for (final u in units) {
      if (isCancelled?.call() ?? false) return false;
      final ctx = ScriptContext(
        scopes: ScriptScopes(globals: globals, collection: collection, environment: environment, iterationData: data, local: local),
        request: request,
        response: response,
        secretKeys: secretKeys,
      );
      ScriptRunResult res;
      try {
        res = await runner(u.event.source, stage, ctx, limits: limits);
      } catch (e) {
        res = ScriptRunResult(outcome: ScriptOutcome.runtimeError, error: 'Script runner failed: $e');
      }
      if (isCancelled?.call() ?? false) {
        results.add(ScriptUnitResult(unit: u, result: res, committed: false));
        return false;
      }
      if (res.outcome == ScriptOutcome.completed) {
        final keys = _commit(res.changes);
        results.add(ScriptUnitResult(unit: u, result: res, committed: true, changedKeys: keys));
      } else {
        results.add(ScriptUnitResult(unit: u, result: res, committed: false));
        if (stage == ScriptStage.preRequest) return false;
      }
    }
    return true;
  }

  List<String> _commit(ScriptChanges c) {
    final keys = <String>[];
    void apply(Map<String, String?> changes, Map<String, String> target, Map<String, String?>? persistent, String label) {
      changes.forEach((k, v) {
        if (v == null) {
          target.remove(k);
        } else {
          target[k] = v;
        }
        persistent?[k] = v;
        keys.add('$label.$k');
      });
    }

    apply(c.globals, globals, globalChanges, 'globals');
    apply(c.collection, collection, collectionChanges, 'collection');
    apply(c.environment, environment, environmentChanges, 'environment');
    apply(c.local, local, null, 'local');
    return keys;
  }

  /// All `pm.test` results in execution order.
  List<ScriptTestResult> get tests => [for (final r in results) ...r.result.tests];

  bool get hasPersistentChanges => globalChanges.isNotEmpty || collectionChanges.isNotEmpty || environmentChanges.isNotEmpty;
}
