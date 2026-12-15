/// Contract between the API Lab request pipeline and the sandboxed Postman-compatible script runtime
/// (spec §9.8). Pure Dart, no Flutter imports. The runtime is an interpreter written in Dart: scripts can
/// only reach what is passed in [ScriptContext], so there is no filesystem, network, clipboard, native or
/// timer access by construction.
library;

/// Which Postman event a script belongs to.
enum ScriptStage { preRequest, postResponse }

/// Variable scopes visible to a script. Values are strings (Postman stores variable values as strings;
/// non-string values set from scripts are converted with JS `String(value)` semantics, objects via JSON).
class ScriptScopes {
  ScriptScopes({
    Map<String, String>? globals,
    Map<String, String>? collection,
    Map<String, String>? environment,
    Map<String, String>? iterationData,
    Map<String, String>? local,
  })  : globals = {...?globals},
        collection = {...?collection},
        environment = {...?environment},
        iterationData = Map.unmodifiable({...?iterationData}),
        local = {...?local};

  final Map<String, String> globals;
  final Map<String, String> collection;
  final Map<String, String> environment;

  /// Read-only runner data row (`pm.iterationData`).
  final Map<String, String> iterationData;

  /// Request/run-local variables (`pm.variables.set`); never persisted.
  final Map<String, String> local;
}

/// Read-only request snapshot (`pm.request`).
class ScriptRequest {
  const ScriptRequest({required this.method, required this.url, this.headers = const [], this.body});
  final String method;
  final String url;
  final List<MapEntry<String, String>> headers; // ordered, duplicates allowed
  final String? body; // raw text body when representable
}

/// Response snapshot (`pm.response`), post-response stage only.
class ScriptResponse {
  const ScriptResponse({required this.code, required this.status, required this.responseTimeMs, this.headers = const [], this.bodyText = ''});
  final int code;
  final String status; // reason phrase, e.g. "OK"
  final int responseTimeMs;
  final List<MapEntry<String, String>> headers;
  final String bodyText; // possibly truncated preview; `json()` parses this
}

class ScriptContext {
  ScriptContext({
    required this.scopes,
    required this.request,
    this.response,
    this.secretKeys = const {},
    this.requestName = '',
    this.requestId = '',
    this.iteration = 0,
    this.iterationCount = 1,
  });
  final ScriptScopes scopes;
  final ScriptRequest request;
  final ScriptResponse? response;

  /// Variable names whose values are secret: their values are masked in console output, error messages and
  /// test names/messages. [ScriptRunResult.changes] carries the real staged values (the caller needs them
  /// to commit), so callers must mask keys in [secretKeys] whenever they display changes.
  final Set<String> secretKeys;

  /// `pm.info.requestName` (additive, optional).
  final String requestName;

  /// `pm.info.requestId` (additive, optional).
  final String requestId;

  /// `pm.info.iteration`: zero-based runner iteration (additive, optional).
  final int iteration;

  /// `pm.info.iterationCount` (additive, optional).
  final int iterationCount;
}

enum ScriptTestStatus { passed, failed, error }

class ScriptTestResult {
  const ScriptTestResult(this.name, this.status, {this.message});
  final String name;
  final ScriptTestStatus status;
  final String? message;
}

enum ScriptConsoleLevel { log, info, warn, error }

class ScriptConsoleLine {
  const ScriptConsoleLine(this.level, this.text);
  final ScriptConsoleLevel level;
  final String text; // bounded and redacted
}

/// Outcome category of one script execution.
enum ScriptOutcome {
  /// Ran to completion (tests may still have failed).
  completed,

  /// Syntax not understood by the supported subset.
  syntaxError,

  /// Threw at runtime (including failed top-level `pm.expect`).
  runtimeError,

  /// Exceeded the wall-clock/step budget and was interrupted.
  timeout,

  /// Exceeded the memory/allocation or output budget.
  resourceLimit,

  /// Used an API outside the supported subset (e.g. `pm.sendRequest`, `require`, `setTimeout`).
  unsupported,
}

/// Staged persistent-scope mutations. `null` value = unset. The caller commits these only when
/// [ScriptRunResult.outcome] is [ScriptOutcome.completed]; otherwise the stage is rolled back.
class ScriptChanges {
  const ScriptChanges({this.globals = const {}, this.collection = const {}, this.environment = const {}, this.local = const {}});
  final Map<String, String?> globals;
  final Map<String, String?> collection;
  final Map<String, String?> environment;
  final Map<String, String?> local;

  bool get isEmpty => globals.isEmpty && collection.isEmpty && environment.isEmpty && local.isEmpty;
}

class ScriptRunResult {
  const ScriptRunResult({
    required this.outcome,
    this.error,
    this.errorLine,
    this.tests = const [],
    this.console = const [],
    this.changes = const ScriptChanges(),
    this.unsupportedApis = const [],
    this.elapsed = Duration.zero,
  });
  final ScriptOutcome outcome;
  final String? error;
  final int? errorLine;
  final List<ScriptTestResult> tests;
  final List<ScriptConsoleLine> console;
  final ScriptChanges changes;
  final List<String> unsupportedApis;
  final Duration elapsed;
}

/// Static analysis used for import compatibility reports and preflight, without executing anything.
class ScriptAnalysis {
  const ScriptAnalysis({required this.parses, this.syntaxError, this.unsupportedApis = const [], this.usedApis = const [], this.mutatesVariables = false});
  final bool parses;
  final String? syntaxError;
  final List<String> unsupportedApis; // e.g. ["pm.sendRequest", "require"]
  final List<String> usedApis; // e.g. ["pm.environment.set", "pm.test"]
  final bool mutatesVariables;

  bool get supported => parses && unsupportedApis.isEmpty;
}

class ScriptLimits {
  const ScriptLimits({this.timeout = const Duration(seconds: 2), this.maxSteps = 5000000, this.maxAllocations = 2000000, this.maxOutputChars = 64 * 1024, this.maxConsoleLines = 200, this.maxCallDepth = 200});
  final Duration timeout;
  final int maxSteps;
  final int maxAllocations; // proxy for the 16 MB memory target
  final int maxOutputChars;
  final int maxConsoleLines;

  /// Maximum nesting of script function calls (additive); deeper recursion ends with [ScriptOutcome.resourceLimit].
  final int maxCallDepth;
}

/// The runtime. Implementations must be synchronous-safe to call from an isolate (`Isolate.run`) and
/// must never throw: every failure is reported through [ScriptRunResult].
abstract class ScriptEngine {
  ScriptAnalysis analyze(String source);

  ScriptRunResult run(String source, ScriptStage stage, ScriptContext context, {ScriptLimits limits = const ScriptLimits()});
}
