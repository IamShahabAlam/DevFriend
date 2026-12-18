import 'dart:async';
import 'dart:isolate';

import 'js_ast.dart';
import 'js_builtins.dart';
import 'js_inspect.dart';
import 'js_interpreter.dart';
import 'js_lexer.dart';
import 'js_parser.dart';
import 'js_values.dart';
import 'pm_bridge.dart';
import 'script_analyzer.dart';
import 'script_api.dart';

/// Scripts longer than this are rejected before parsing.
const int kMaxScriptSourceLength = 512 * 1024;

/// Extra time [runSandboxedScript] allows beyond `limits.timeout` before killing the isolate.
const Duration kScriptKillGrace = Duration(milliseconds: 500);

/// Sandboxed Postman-subset script runtime (spec §9.8): a JavaScript-subset interpreter written in Dart.
/// Scripts can reach only the globals this runtime defines (`pm`, `console`, `JSON`, `Math`, ...): no
/// Dart objects, files, network, timers or native APIs. All budgets in [ScriptLimits] are enforced.
class SandboxScriptEngine implements ScriptEngine {
  const SandboxScriptEngine();

  @override
  ScriptAnalysis analyze(String source) {
    try {
      if (source.length > kMaxScriptSourceLength) {
        return const ScriptAnalysis(parses: false, syntaxError: 'Script is too large to analyze.');
      }
      return analyzeScript(source);
    } on StackOverflowError {
      return const ScriptAnalysis(parses: false, syntaxError: 'Script nesting is too deep.');
    } catch (e) {
      return ScriptAnalysis(parses: false, syntaxError: 'Script could not be analyzed: $e');
    }
  }

  @override
  ScriptRunResult run(String source, ScriptStage stage, ScriptContext context, {ScriptLimits limits = const ScriptLimits()}) {
    final clock = Stopwatch()..start();
    PmBridge? bridge;
    Interpreter? it;
    ScriptRunResult build(ScriptOutcome outcome, {String? error, int? line, List<String> extraUnsupported = const []}) {
      final redact = bridge?.redactor.apply ?? (String s) => s;
      final unsupported = <String>[...?it?.unsupportedHits];
      for (final u in extraUnsupported) {
        if (!unsupported.contains(u)) unsupported.add(u);
      }
      return ScriptRunResult(
        outcome: outcome,
        error: error == null ? null : redact(error),
        errorLine: line,
        tests: List.unmodifiable(bridge?.tests ?? const <ScriptTestResult>[]),
        console: bridge?.finishConsole() ?? const [],
        changes: bridge?.changes ?? const ScriptChanges(),
        unsupportedApis: List.unmodifiable(unsupported),
        elapsed: clock.elapsed,
      );
    }

    try {
      if (source.length > kMaxScriptSourceLength) {
        return build(ScriptOutcome.resourceLimit, error: 'Script is larger than $kMaxScriptSourceLength characters.');
      }
      final Program program;
      try {
        program = parseProgram(source);
      } on JsSyntaxError catch (e) {
        return build(ScriptOutcome.syntaxError, error: 'SyntaxError: ${e.message}', line: e.line);
      } on StackOverflowError {
        return build(ScriptOutcome.syntaxError, error: 'SyntaxError: script nesting is too deep');
      }
      it = Interpreter(limits, clock);
      installBuiltins(it);
      bridge = PmBridge(it, context, stage)..install();
      it.runProgram(program);
      return build(ScriptOutcome.completed);
    } on JsThrow catch (e) {
      final v = e.value;
      final text = v is JsError
          ? '${v.errorName}: ${v.message}'
          : 'Uncaught ${it == null ? '$v' : inspectValue(it, v, budget: 2000)}';
      return build(ScriptOutcome.runtimeError, error: text, line: e.line);
    } on ScriptAbort catch (e) {
      return build(e.outcome, error: e.message, line: e.line ?? it?.line, extraUnsupported: [if (e.api != null) e.api!]);
    } on StackOverflowError {
      return build(ScriptOutcome.resourceLimit, error: 'Maximum call stack size exceeded.', line: it?.line);
    } on OutOfMemoryError {
      return build(ScriptOutcome.resourceLimit, error: 'Script ran out of memory.', line: it?.line);
    } catch (e) {
      return build(ScriptOutcome.runtimeError, error: 'Internal script engine error: $e', line: it?.line);
    }
  }
}

class _SandboxJob {
  _SandboxJob(this.port, this.source, this.stage, this.context, this.limits);
  final SendPort port;
  final String source;
  final ScriptStage stage;
  final ScriptContext context;
  final ScriptLimits limits;
}

void _sandboxEntry(_SandboxJob job) {
  final result = const SandboxScriptEngine().run(job.source, job.stage, job.context, limits: job.limits);
  Isolate.exit(job.port, result);
}

/// Runs [source] in a separate isolate that is killed after `limits.timeout` plus a grace period, so even
/// pathological regular expressions cannot hang the app. Never throws.
Future<ScriptRunResult> runSandboxedScript(
  String source,
  ScriptStage stage,
  ScriptContext context, {
  ScriptLimits limits = const ScriptLimits(),
}) async {
  final clock = Stopwatch()..start();
  final port = ReceivePort();
  final done = Completer<ScriptRunResult>();
  Isolate? isolate;
  Timer? timer;

  void finish(ScriptRunResult r) {
    if (!done.isCompleted) done.complete(r);
  }

  try {
    port.listen((Object? msg) {
      if (msg is ScriptRunResult) {
        finish(msg);
      } else if (msg is List) {
        finish(ScriptRunResult(
          outcome: ScriptOutcome.runtimeError,
          error: 'Script isolate failed: ${msg.isNotEmpty ? msg.first : 'unknown error'}',
          elapsed: clock.elapsed,
        ));
      } else if (msg == null) {
        finish(ScriptRunResult(
          outcome: ScriptOutcome.runtimeError,
          error: 'Script isolate exited without a result.',
          elapsed: clock.elapsed,
        ));
      }
    });
    timer = Timer(limits.timeout + kScriptKillGrace, () {
      isolate?.kill(priority: Isolate.immediate);
      finish(ScriptRunResult(
        outcome: ScriptOutcome.timeout,
        error: 'Script was stopped after ${limits.timeout.inMilliseconds} ms (hard limit).',
        elapsed: clock.elapsed,
      ));
    });
    isolate = await Isolate.spawn<_SandboxJob>(
      _sandboxEntry,
      _SandboxJob(port.sendPort, source, stage, context, limits),
      onExit: port.sendPort,
      onError: port.sendPort,
      errorsAreFatal: true,
      debugName: 'devfriend-script',
    );
    if (done.isCompleted) isolate.kill(priority: Isolate.immediate);
  } catch (e) {
    finish(ScriptRunResult(
      outcome: ScriptOutcome.runtimeError,
      error: 'Could not start the script sandbox: $e',
      elapsed: clock.elapsed,
    ));
  }
  final result = await done.future;
  timer?.cancel();
  port.close();
  if (result.outcome == ScriptOutcome.timeout) isolate?.kill(priority: Isolate.immediate);
  return result;
}
