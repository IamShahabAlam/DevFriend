import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:get/get.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../app/utils/custom_functions/logger.dart';
import '../../repositories/api_lab/api_history.dart';
import '../../repositories/api_lab/api_workspace.dart';
import '../../providers/api_lab/cookie_jar.dart';
import '../../providers/api_lab/http_engine.dart';
import '../../providers/api_lab/oauth2.dart';
import '../../../domain/api_lab/assertions.dart';
import '../../../domain/api_lab/http_types.dart';
import '../../../domain/api_lab/model.dart';
import '../../../domain/api_lab/request_builder.dart';
import '../../../domain/api_lab/runner.dart';
import '../../../domain/api_lab/script_pipeline.dart';
import '../../../domain/api_lab/variables.dart';
import '../../../domain/api_lab/scripting/sandbox_engine.dart';
import '../../../domain/api_lab/scripting/script_api.dart';

/// What the user reviews before sending: the exact preflight plus the script gate (spec §9.5, §9.8).
class SendPlan {
  SendPlan({required this.preflight, required this.gate, required this.chain, required this.environment, this.extraIssues = const []});
  final Preflight preflight;
  final ScriptGate gate;
  final RequestChain chain;
  final ApiEnvironment? environment;

  /// Issues the preparer cannot know (e.g. an expired OAuth token without refresh token).
  final List<PreflightIssue> extraIssues;

  bool get scriptsWillRun => gate.hasScripts && gate.consent && gate.allSupported;

  /// A pre-request script that will run may set variables (unresolved ones might resolve after it).
  bool get scriptsMaySetVariables => scriptsWillRun && gate.analyses.any((a) => a.mutatesVariables);

  List<PreflightIssue> get issues => [...preflight.issues, ...extraIssues];
  List<PreflightIssue> get blocking => issues.where((i) => i.level == IssueLevel.block).toList();
  List<PreflightIssue> get confirmations => issues.where((i) => i.level == IssueLevel.confirm).toList();
  List<PreflightIssue> get warnings => issues.where((i) => i.level == IssueLevel.warning || i.level == IssueLevel.info).toList();

  /// Only unresolved variables block (the user may send the literal placeholders explicitly).
  bool get onlyUnresolvedBlocks => blocking.isNotEmpty && blocking.every((i) => i.code == IssueCode.unresolved);
  bool get blockedByUnsupportedAuth => blocking.any((i) => i.code == IssueCode.unsupportedAuth);
}

/// One finished execution (or a request that was not sent, with the reason in [response]).
class ExecutionResult {
  ExecutionResult({
    required this.request,
    required this.response,
    this.preflight,
    this.assertions = const [],
    this.scripts = const [],
    this.scriptsSkipped = false,
    this.postScriptsSkipped = false,
    this.changedKeys = const [],
    this.unpersistedEnvironmentChanges = false,
    this.sent = true,
  });

  /// Snapshot of the request that was executed.
  final ApiRequest request;
  final ApiResponseData response;
  final Preflight? preflight;
  final List<AssertionResult> assertions;
  final List<ScriptUnitResult> scripts;

  /// Scripts exist but the user chose "Send without scripts".
  final bool scriptsSkipped;

  /// Post-response scripts did not run because there was no HTTP response.
  final bool postScriptsSkipped;

  /// `scope.key` names changed by committed scripts (values never included).
  final List<String> changedKeys;

  /// A script set environment variables while no environment was active: they were not persisted.
  final bool unpersistedEnvironmentChanges;

  /// False when the request was blocked before anything left the device.
  final bool sent;

  List<ScriptTestResult> get tests => [for (final s in scripts) ...s.result.tests];

  int get passed => assertions.where((a) => a.status == AssertionOutcome.passed).length + tests.where((t) => t.status == ScriptTestStatus.passed).length;
  int get failed => assertions.where((a) => a.status == AssertionOutcome.failed).length + tests.where((t) => t.status == ScriptTestStatus.failed).length;
  int get errors =>
      assertions.where((a) => a.status == AssertionOutcome.error).length +
      tests.where((t) => t.status == ScriptTestStatus.error).length +
      scripts.where((s) => s.result.outcome != ScriptOutcome.completed).length;
  int get skipped => assertions.where((a) => a.status == AssertionOutcome.skipped).length;

  RunnerStepResult toStep({int iteration = 0}) => RunnerStepResult(
        requestId: request.id,
        name: request.name,
        method: response.method,
        url: redactUrl(response.requestUrl),
        iteration: iteration,
        status: response.status,
        durationMs: response.elapsed.inMilliseconds,
        passed: passed,
        failed: failed,
        errors: errors,
        skipped: skipped,
        errorKind: response.errorKind?.name,
        error: response.errorMessage == null ? null : _redactError(response.errorMessage!),
      );
}

String _redactError(String message) => message.replaceAllMapped(RegExp(r'https?://[^\s"]+'), (m) => redactUrl(m.group(0)!));

/// Sends API Lab requests: variable resolution, script pipeline, HTTP engine, assertions, history. One
/// instance for the app (permanent); the HTTP engine and script runner are injectable for tests.
class ApiLabService extends GetxService {
  ApiLabService({ApiHttpEngine? engine, ScriptRunnerFn? scriptRunner, ScriptEngine? analyzer, OAuth2Client? oauth})
      : _engine = engine,
        runner = scriptRunner ?? runSandboxedScript,
        analyzer = analyzer ?? const SandboxScriptEngine(),
        _oauth = oauth;

  static ApiLabService get to => Get.find();

  final CookieJars cookies = CookieJars();
  ApiHttpEngine? _engine;
  ApiHttpEngine get engine => _engine ??= DioHttpEngine(cookies: cookies);
  final ScriptRunnerFn runner;
  final ScriptEngine analyzer;
  final OAuth2Client? _oauth;

  /// The latest execution of the editor (shown by the dedicated response screen).
  final lastResult = Rxn<ExecutionResult>();

  ApiWorkspace get _ws => ApiWorkspace.to;

  String cookieScopeFor(ApiEnvironment? env) => env?.id ?? 'default';

  /// Variable context for [request] with the active environment (or [environment] when given).
  ResolutionContext contextFor(RequestChain chain, {ApiEnvironment? environment, bool useActive = true, Map<String, String> data = const {}, Map<String, String> local = const {}}) {
    final env = environment ?? (useActive ? _ws.activeEnvironment : null);
    return ResolutionContext.fromEntries(
      globals: _ws.globalsFor(chain.collection).variables,
      collection: chain.collection?.variables ?? const [],
      environment: env?.variables ?? const [],
      data: data,
      local: local,
    );
  }

  Future<(String?, PreflightIssue?)> _oauthToken(EffectiveAuth eff) async {
    final a = eff.auth;
    if (a == null || a.type != AuthTypes.oauth2 || eff.ownerId == null) return (null, null);
    final t = await _ws.tokens.read(eff.ownerId!);
    if (t == null) return (null, null);
    if (!t.isExpired()) return (t.accessToken, null);
    if (t.refreshToken != null) {
      try {
        final cfg = OAuthConfig.fromValues(a.values);
        final fresh = await (_oauth ?? OAuth2Client()).refresh(cfg, t.refreshToken!);
        await _ws.tokens.write(eff.ownerId!, fresh);
        return (fresh.accessToken, null);
      } catch (e) {
        Logger.logs('OAuth refresh failed: ${e.runtimeType}');
      }
    }
    return (null, PreflightIssue(IssueCode.oauthToken, IssueLevel.block, 'The OAuth 2.0 access token (${eff.source}) has expired. Get a new token in the Auth tab.'));
  }

  PrepareOptions _options(ApiEnvironment? env, String? token, PreflightOverrides overrides) => PrepareOptions(
        useCookies: _ws.cookiesEnabled.value,
        cookieScope: cookieScopeFor(env),
        oauthAccessToken: token,
        resolveFile: _ws.resolveFile,
        overrides: overrides,
      );

  /// Preflight preview: exactly what [execute] would prepare (without running scripts).
  Future<SendPlan> plan(ApiRequest request, {PreflightOverrides overrides = const PreflightOverrides()}) async {
    await _ws.ensureLoaded();
    final chain = await _ws.chainFor(request);
    final env = _ws.activeEnvironment;
    final eff = resolveEffectiveAuth(request, chain.folders, chain.collection);
    final (token, tokenIssue) = await _oauthToken(eff);
    final pre = prepareRequest(request: request, folders: chain.folders, collection: chain.collection, context: contextFor(chain), options: _options(env, token, overrides));
    final gate = analyzeScriptGate(engine: analyzer, request: request, folders: chain.folders, collection: chain.collection);
    return SendPlan(preflight: pre, gate: gate, chain: chain, environment: env, extraIssues: [?tokenIssue]);
  }

  Set<String> _secretKeys(RequestChain chain, ApiEnvironment? env) => {
        for (final v in [..._ws.globalsFor(chain.collection).variables, ...?chain.collection?.variables, ...?env?.variables])
          if (v.secret) v.key.trim(),
      };

  static void _overlay(Map<String, VarValue> scope, Map<String, String?> changes) {
    changes.forEach((k, v) {
      if (v == null) {
        scope.remove(k);
      } else {
        scope[k] = VarValue(v, secret: scope[k]?.secret ?? false);
      }
    });
  }

  /// Executes [request]: pre-request scripts (when [runScripts] and allowed), resolve, send, post-response
  /// scripts, native assertions, persistence of committed script variable changes and a redacted history
  /// entry. Never throws.
  Future<ExecutionResult> execute(
    ApiRequest request, {
    PreflightOverrides overrides = const PreflightOverrides(),
    bool runScripts = true,
    CancelToken? cancel,
    TransferProgress? onProgress,
    Map<String, String> data = const {},
    int iteration = 0,
    int iterationCount = 1,
    bool recordHistory = true,
  }) async {
    final snapshot = request.copy();
    try {
      await _ws.ensureLoaded();
      final chain = await _ws.chainFor(snapshot);
      final env = _ws.activeEnvironment;
      final gate = analyzeScriptGate(engine: analyzer, request: snapshot, folders: chain.folders, collection: chain.collection);
      final doScripts = runScripts && gate.hasScripts && gate.consent && gate.allSupported;
      final skippedScripts = gate.hasScripts && !doScripts;
      final eff = resolveEffectiveAuth(snapshot, chain.folders, chain.collection);
      final (token, tokenIssue) = await _oauthToken(eff);

      ScriptSession? session;
      if (doScripts) {
        final base = contextFor(chain, data: data);
        session = ScriptSession(
          globals: base.plain(VarScope.global),
          collection: base.plain(VarScope.collection),
          environment: base.plain(VarScope.environment),
          data: data,
          secretKeys: _secretKeys(chain, env),
          runner: runner,
        );
        final pre = scriptsFor(ScriptStage.preRequest, snapshot, chain.folders, chain.collection);
        if (pre.isNotEmpty) {
          final draft = prepareRequest(
            request: snapshot,
            folders: chain.folders,
            collection: chain.collection,
            context: base,
            options: _options(env, token, const PreflightOverrides(allowUnresolved: true, skipUnsupportedAuth: true, allowPlainHttp: true)),
          );
          final ok = await session.runStage(ScriptStage.preRequest, pre, _scriptRequest(snapshot, draft), isCancelled: () => cancel?.isCancelled ?? false);
          if (!ok) {
            final failed = session.results.where((r) => !r.committed).lastOrNull;
            final cancelled = cancel?.isCancelled ?? false;
            return ExecutionResult(
              request: snapshot,
              sent: false,
              scripts: session.results,
              response: ApiResponseData(
                requestUrl: redactUrl(draft.resolvedUrl),
                method: snapshot.method,
                errorKind: cancelled ? TransportErrorKind.cancelled : TransportErrorKind.blocked,
                errorMessage: cancelled
                    ? 'Cancelled while the pre-request scripts were running. Nothing was sent.'
                    : 'Not sent: pre-request script (${failed?.unit.where ?? 'script'}) ended with "${scriptOutcomeLabel(failed?.result.outcome ?? ScriptOutcome.runtimeError)}"${failed?.result.error == null ? '' : ': ${failed!.result.error}'}. Its variable changes were rolled back.',
              ),
            );
          }
        }
      }

      final ctx = contextFor(chain, data: data, local: session?.local ?? const {});
      if (session != null) {
        _overlay(ctx.scopes[VarScope.global]!, session.globalChanges);
        _overlay(ctx.scopes[VarScope.collection]!, session.collectionChanges);
        _overlay(ctx.scopes[VarScope.environment]!, session.environmentChanges);
      }
      final preflight = prepareRequest(request: snapshot, folders: chain.folders, collection: chain.collection, context: ctx, options: _options(env, token, overrides));
      final blocking = [...preflight.blocking, ...preflight.confirmations, ?tokenIssue];
      if (preflight.prepared == null || blocking.isNotEmpty) {
        return ExecutionResult(
          request: snapshot,
          preflight: preflight,
          sent: false,
          scripts: session?.results ?? const [],
          scriptsSkipped: skippedScripts,
          response: ApiResponseData(
            requestUrl: redactUrl(preflight.resolvedUrl),
            method: snapshot.method,
            errorKind: preflight.issues.any((i) => i.code == IssueCode.invalidUrl) ? TransportErrorKind.invalidUrl : TransportErrorKind.blocked,
            errorMessage: 'Not sent. ${blocking.map((i) => i.message).join(' ')}',
          ),
        );
      }

      final response = await engine.send(preflight.prepared!, cancel: cancel, onProgress: onProgress);

      var postSkipped = false;
      if (session != null) {
        final post = scriptsFor(ScriptStage.postResponse, snapshot, chain.folders, chain.collection);
        if (post.isNotEmpty) {
          if (response.isHttp) {
            await session.runStage(
              ScriptStage.postResponse,
              post,
              _scriptRequest(snapshot, preflight),
              response: ScriptResponse(
                code: response.status!,
                status: response.reason ?? '',
                responseTimeMs: response.elapsed.inMilliseconds,
                headers: response.headers,
                bodyText: utf8.decode(response.bodyPreview, allowMalformed: true),
              ),
            );
          } else {
            postSkipped = true;
          }
        }
      }

      final assertions = evaluateAssertions(snapshot.assertions, response);

      var unpersisted = false;
      final changed = <String>[];
      if (session != null && session.hasPersistentChanges) {
        try {
          await _ws.applyVariableChanges(_ws.globalsFor(chain.collection), session.globalChanges);
          if (session.environmentChanges.isNotEmpty) {
            if (env != null) {
              await _ws.applyVariableChanges(env, session.environmentChanges);
            } else {
              unpersisted = true;
            }
          }
          if (snapshot.collectionId != null) await _ws.applyCollectionVariableChanges(snapshot.collectionId!, session.collectionChanges);
        } catch (e) {
          Logger.logs('Persisting script variable changes failed: $e');
        }
      }
      for (final r in session?.results ?? const <ScriptUnitResult>[]) {
        changed.addAll(r.changedKeys);
      }

      if (recordHistory && _ws.historyEnabled.value) {
        try {
          await ApiHistoryStore.to.record(HistoryEntry.of(snapshot, response));
        } catch (e) {
          Logger.logs('API history write failed: $e');
        }
      }
      return ExecutionResult(
        request: snapshot,
        response: response,
        preflight: preflight,
        assertions: assertions,
        scripts: session?.results ?? const [],
        scriptsSkipped: skippedScripts,
        postScriptsSkipped: postSkipped,
        changedKeys: changed,
        unpersistedEnvironmentChanges: unpersisted,
      );
    } catch (e) {
      Logger.logs('API execute failed: $e');
      return ExecutionResult(
        request: snapshot,
        sent: false,
        response: ApiResponseData(requestUrl: redactUrl(snapshot.rawUrl), method: snapshot.method, errorKind: TransportErrorKind.unknown, errorMessage: 'The request could not be executed: $e'),
      );
    }
  }

  ScriptRequest _scriptRequest(ApiRequest r, Preflight p) {
    final body = p.prepared?.body;
    return ScriptRequest(
      method: r.method,
      url: p.resolvedUrl,
      headers: p.prepared?.headers ?? const [],
      body: body?.kind == PreparedBodyKind.text ? body!.text : null,
    );
  }

  /// Gets an OAuth 2.0 token for [auth] owned by [ownerId] and stores it in secure storage.
  Future<OAuthToken> fetchOAuthToken(ApiAuth auth, String ownerId, RequestChain chain) async {
    final resolver = VariableResolver(contextFor(chain));
    final values = auth.values.map((k, v) => MapEntry(k, resolver.resolve(v).text));
    final cfg = OAuthConfig.fromValues(values);
    final client = _oauth ?? OAuth2Client();
    final OAuthToken token;
    switch (cfg.grant) {
      case OAuthGrant.clientCredentials:
        token = await client.clientCredentials(cfg);
      case OAuthGrant.authorizationCode || OAuthGrant.authorizationCodePkce:
        token = await client.authorizationCodePkce(cfg, openBrowser: (uri) => launchUrl(uri, mode: LaunchMode.externalApplication));
      case OAuthGrant.unsupported:
        throw OAuthException('The grant type "${cfg.grantRaw}" is not supported. Use client credentials or authorization code (PKCE).');
    }
    await _ws.tokens.write(ownerId, token);
    return token;
  }
}
