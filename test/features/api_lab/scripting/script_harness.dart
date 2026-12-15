// Shared helpers for the script runtime tests (not a test file itself).
import 'package:devfriend/features/api_lab/scripting/sandbox_engine.dart';
import 'package:devfriend/features/api_lab/scripting/script_api.dart';
import 'package:flutter_test/flutter_test.dart';

const SandboxScriptEngine engine = SandboxScriptEngine();

ScriptRequest defaultRequest({String method = 'GET', String url = 'https://api.example.test/v1/items?page=2&q=a%20b'}) =>
    ScriptRequest(
      method: method,
      url: url,
      headers: const [MapEntry('Accept', 'application/json'), MapEntry('X-Trace', 't-1')],
      body: '{"hello":"world"}',
    );

ScriptResponse jsonResponse(String body, {int code = 200, String status = 'OK', List<MapEntry<String, String>>? headers}) =>
    ScriptResponse(
      code: code,
      status: status,
      responseTimeMs: 120,
      headers: headers ?? const [MapEntry('Content-Type', 'application/json; charset=utf-8'), MapEntry('X-Rate', '10')],
      bodyText: body,
    );

ScriptContext ctx({
  ScriptScopes? scopes,
  ScriptRequest? request,
  ScriptResponse? response,
  Set<String> secretKeys = const {},
}) =>
    ScriptContext(scopes: scopes ?? ScriptScopes(), request: request ?? defaultRequest(), response: response, secretKeys: secretKeys);

/// Runs [src] synchronously with the engine.
ScriptRunResult run(
  String src, {
  ScriptStage stage = ScriptStage.postResponse,
  ScriptScopes? scopes,
  ScriptResponse? response,
  ScriptRequest? request,
  Set<String> secretKeys = const {},
  ScriptLimits limits = const ScriptLimits(),
}) =>
    engine.run(
      src,
      stage,
      ctx(scopes: scopes, request: request, response: response ?? (stage == ScriptStage.postResponse ? jsonResponse('{}') : null), secretKeys: secretKeys),
      limits: limits,
    );

/// Runs [src], expects it to complete and returns the console output, one line per `console.log`.
String out(String src, {ScriptStage stage = ScriptStage.postResponse, ScriptScopes? scopes, ScriptResponse? response}) {
  final r = run(src, stage: stage, scopes: scopes, response: response);
  expect(r.outcome, ScriptOutcome.completed, reason: 'error: ${r.error} (line ${r.errorLine})');
  return r.console.map((l) => l.text).join('\n');
}

/// Evaluates a single expression and returns its console rendering.
String js(String expr) => out('console.log($expr)');

/// Expects [src] to fail with a runtime error whose message contains [fragment].
ScriptRunResult expectRuntimeError(String src, String fragment, {ScriptStage stage = ScriptStage.postResponse}) {
  final r = run(src, stage: stage);
  expect(r.outcome, ScriptOutcome.runtimeError, reason: 'error: ${r.error}');
  expect(r.error, contains(fragment));
  return r;
}
