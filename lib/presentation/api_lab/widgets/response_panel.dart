import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:xml/xml.dart';

import '../../../app/utils/custom_functions/logger.dart';
import '../../../app/config/app_theme.dart';
import '../../../app/config/tokens.dart';
import '../../../app/utils/custom_functions/format.dart';
import '../../../app/utils/custom_widgets/df_components.dart';
import '../../../app/utils/custom_widgets/df_io.dart';
import '../../../app/utils/custom_widgets/df_local.dart';
import '../../../data/repositories/api_lab/api_history.dart';
import '../../../data/repositories/api_lab/api_workspace.dart';
import '../../../data/providers/api_lab/cookie_jar.dart';
import '../../../domain/api_lab/assertions.dart';
import '../../../domain/api_lab/http_types.dart';
import '../../../domain/api_lab/json_tokens.dart';
import '../../../domain/api_lab/request_builder.dart' show redactUrl;
import '../../../domain/api_lab/script_pipeline.dart';
import '../../../domain/api_lab/scripting/script_api.dart';
import '../../../data/services/api_lab/api_lab_service.dart';
import 'api_widgets.dart';
import 'json_tree.dart';
import 'variable_fields.dart';

enum BodyView { pretty, raw, tree }

/// Characters of body text rendered at once (the rest is available through Show more / Share / Save).
const int bodyDisplayChunk = 128 * 1024;

/// Decoded and classified response body (computed once per response).
class BodyInfo {
  BodyInfo._({required this.text, required this.validUtf8, required this.binary, this.json, this.jsonError, this.pretty, required this.kind});

  final String text;
  final bool validUtf8;
  final bool binary;
  final dynamic json;
  final String? jsonError;
  final String? pretty;

  /// json | xml | html | image | text | binary | empty
  final String kind;

  static BodyInfo of(ApiResponseData r) {
    final bytes = r.bodyPreview;
    final ct = (r.contentType ?? '').toLowerCase();
    if (bytes.isEmpty) return BodyInfo._(text: '', validUtf8: true, binary: false, kind: 'empty');
    if (ct.startsWith('image/')) return BodyInfo._(text: '', validUtf8: false, binary: true, kind: 'image');
    String text;
    var valid = true;
    try {
      text = utf8.decode(bytes);
    } on FormatException {
      valid = false;
      text = utf8.decode(bytes, allowMalformed: true);
    }
    final nul = bytes.take(4096).contains(0);
    if ((!valid && (nul || ct.contains('octet-stream') || ct.contains('pdf') || ct.contains('zip'))) || nul) {
      return BodyInfo._(text: '', validUtf8: false, binary: true, kind: 'binary');
    }
    final t = text.trimLeft();
    final looksJson = ct.contains('json') || t.startsWith('{') || t.startsWith('[');
    if (looksJson) {
      try {
        final j = jsonDecode(text);
        return BodyInfo._(text: text, validUtf8: valid, binary: false, json: j, pretty: const JsonEncoder.withIndent('  ').convert(j), kind: 'json');
      } on FormatException catch (e) {
        if (ct.contains('json')) {
          return BodyInfo._(text: text, validUtf8: valid, binary: false, jsonError: r.previewTruncated ? 'The preview is truncated, so the JSON cannot be parsed completely.' : 'Malformed JSON: ${e.message}', kind: 'text');
        }
      }
    }
    if (ct.contains('html') || t.toLowerCase().startsWith('<!doctype html') || t.toLowerCase().startsWith('<html')) {
      return BodyInfo._(text: text, validUtf8: valid, binary: false, kind: 'html');
    }
    if (ct.contains('xml') || (t.startsWith('<?xml'))) {
      String? pretty;
      try {
        pretty = XmlDocument.parse(text).toXmlString(pretty: true, indent: '  ');
      } catch (_) {
        pretty = null;
      }
      return BodyInfo._(text: text, validUtf8: valid, binary: false, pretty: pretty, kind: 'xml');
    }
    return BodyInfo._(text: text, validUtf8: valid, binary: false, kind: 'text');
  }
}

/// Response viewer (API-S08): summary, Body (pretty / raw / tree with search), Headers, Cookies, Tests and
/// Details. HTML is shown as source text and never rendered or executed.
class ResponsePanel extends StatelessWidget {
  const ResponsePanel({super.key, required this.response, this.result, this.name = 'Response', this.requestId, this.allowSave = true, this.onOpenFull, this.cookieScope});

  final ApiResponseData response;
  final ExecutionResult? result;
  final String name;
  final String? requestId;
  final bool allowSave;
  final VoidCallback? onOpenFull;
  final String? cookieScope;

  ApiResponseData get r => response;

  List<StoredCookie> get _cookies {
    final uri = Uri.tryParse(r.finalUrl);
    if (uri == null) return const [];
    return [for (final h in r.headerAll('set-cookie')) ?parseSetCookie(h, uri)];
  }

  int get _testCount => (result?.assertions.length ?? 0) + (result?.tests.length ?? 0) + (result?.scripts.length ?? 0);

  @override
  Widget build(BuildContext context) {
    return DfLocal<ResponsePanelController>(create: () => ResponsePanelController(response), didUpdate: (c) => c.sync(response), builder: (c) => _panel(context, c));
  }

  Widget _panel(BuildContext context, ResponsePanelController c) {
    final tabs = ['Body', 'Headers (${r.headers.length})', 'Cookies (${_cookies.length})', 'Tests ($_testCount)', 'Details'];
    final selected = tabs.firstWhere((t) => t.startsWith(c.tab));
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _summary(context, c),
        const SizedBox(height: 4),
        DfChoiceChips<String>(values: tabs, selected: selected, label: (t) => t, onSelected: (t) => c.setTab(t.split(' ').first)),
        const SizedBox(height: 4),
        DfCard(
          padding: const EdgeInsets.all(10),
          child: switch (c.tab) {
            'Headers' => _headers(context, c),
            'Cookies' => _cookiesTab(context),
            'Tests' => _tests(context),
            'Details' => _details(context),
            _ => _bodyTab(context, c),
          },
        ),
      ],
    );
  }

  // ─────────────────────────────────────────── summary

  Widget _summary(BuildContext context, ResponsePanelController c) {
    final status = r.status;
    final tone = r.errorKind != null
        ? DfTone.error
        : status == null
            ? DfTone.neutral
            : status < 300
                ? DfTone.success
                : status < 400
                    ? DfTone.info
                    : status < 500
                        ? DfTone.warning
                        : DfTone.error;
    final label = r.errorKind != null ? transportErrorLabel(r.errorKind!) : '$status${(r.reason ?? '').isEmpty ? '' : ' ${r.reason}'}';
    return DfCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Wrap(
            spacing: 8,
            runSpacing: 4,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              DfStatusChip(label, tone: tone, icon: r.errorKind != null ? Icons.error_outline_rounded : Icons.check_rounded),
              Text('${r.elapsed.inMilliseconds} ms', style: context.tt.bodyMedium?.copyWith(fontWeight: FontWeight.w600)),
              Text(Format.bytes(r.bodyBytes), style: context.tt.bodyMedium?.copyWith(fontWeight: FontWeight.w600)),
              if (r.contentType != null) Text(r.contentType!.split(';').first, style: context.tt.bodySmall),
            ],
          ),
          if (r.errorKind != null) ...[
            const SizedBox(height: 10),
            DfBanner(
              '${r.errorMessage ?? transportErrorLabel(r.errorKind!)}${r.requestMayHaveBeenSent ? '\n\nThe request may already have reached the server; cancelling cannot undo server-side effects.' : ''}',
              tone: r.errorKind == TransportErrorKind.cancelled ? DfTone.warning : DfTone.error,
            ),
          ],
          const SizedBox(height: 4),
          Text('${r.method} · ${redactUrl(r.finalUrl)}', style: context.tt.bodySmall, maxLines: 2, overflow: TextOverflow.ellipsis),
          if (r.isHttp) ...[
            DfOutputActions(
              onCopy: c.body.binary ? null : () => DfFeedback.copy(c.body.pretty ?? c.body.text, what: 'Response body'),
              onShare: () => _share(c),
              onSave: allowSave ? _saveResponse : null,
              extra: [
                if (r.bodyFilePath != null || c.body.binary)
                  OutlinedButton.icon(onPressed: () => _shareFile(c), icon: const Icon(Icons.save_alt_rounded, size: 18), label: const Text('Save file')),
                if (onOpenFull != null)
                  OutlinedButton.icon(key: const ValueKey('api-open-response'), onPressed: onOpenFull, icon: const Icon(Icons.open_in_full_rounded, size: 18), label: const Text('Full screen')),
              ],
            ),
          ],
        ],
      ),
    );
  }

  Future<void> _share(ResponsePanelController c) async {
    if (c.body.binary || r.bodyFilePath != null) return _shareFile(c);
    await DfFeedback.shareText(c.body.pretty ?? c.body.text, subject: name);
  }

  Future<void> _shareFile(ResponsePanelController c) async {
    try {
      final ext = c.body.kind == 'json' ? 'json' : (c.body.kind == 'xml' ? 'xml' : (c.body.kind == 'html' ? 'html' : (c.body.binary ? 'bin' : 'txt')));
      final name = 'response-${DateTime.now().millisecondsSinceEpoch}.$ext';
      final List<int> bytes = r.bodyFilePath != null && File(r.bodyFilePath!).existsSync() ? await File(r.bodyFilePath!).readAsBytes() : r.bodyPreview;
      await DfFeedback.shareBytes(bytes, name, mime: r.contentType?.split(';').first);
    } catch (e) {
      Logger.logs('Share response file failed: $e');
      DfFeedback.toast('Could not share the response file', error: true);
    }
  }

  Future<void> _saveResponse() async {
    try {
      final s = SavedResponse.of(name, requestId, r);
      await ApiHistoryStore.to.saveResponse(s);
      DfFeedback.toast(s.truncated ? 'Response saved (body limited to the first 2 MB)' : 'Response saved');
    } catch (e) {
      Logger.logs('Save response failed: $e');
      DfFeedback.toast('Could not save the response', error: true);
    }
  }

  // ─────────────────────────────────────────── body

  Widget _bodyTab(BuildContext context, ResponsePanelController c) {
    final b = c.body;
    final notes = <Widget>[
      if (r.previewTruncated)
        DfBanner(
          'The preview shows the first ${Format.bytes(r.bodyPreview.length)} of ${Format.bytes(r.bodyBytes)}.${r.bodyFilePath != null ? ' The full body is kept in a temporary file: use Save file or Share.' : ''}',
          tone: DfTone.warning,
          title: 'Body truncated',
        ),
      if (r.limitExceeded) const DfBanner('The body exceeded the 50 MB safety limit; the download was stopped.', tone: DfTone.warning),
      if (b.kind == 'html') const DfBanner('HTML is shown as source text. It is never rendered or executed in DevFriend.', tone: DfTone.info),
      if (!b.validUtf8 && !b.binary) const DfBanner('The body contains bytes that are not valid UTF-8; they are shown as �.', tone: DfTone.warning),
      if (b.jsonError != null) DfBanner(b.jsonError!, tone: DfTone.warning, title: 'Shown as raw text'),
    ];
    if (b.kind == 'empty') {
      return Column(children: [...notes, Text(r.isHttp ? 'Empty body (0 bytes).' : 'No response body.', style: context.tt.bodyMedium)]);
    }
    if (b.binary) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ...notes,
          if (b.kind == 'image' && !r.previewTruncated)
            ClipRRect(
              borderRadius: BorderRadius.circular(DfTokens.rMedium),
              child: Image.memory(Uint8List.fromList(r.bodyPreview), fit: BoxFit.contain, errorBuilder: (_, _, _) => const Text('The image could not be decoded.')),
            ),
          const SizedBox(height: 8),
          Text('Binary content (${r.contentType ?? 'unknown type'}), ${Format.bytes(r.bodyBytes)}. Use Save file or Share to keep it.', style: context.tt.bodyMedium),
        ],
      );
    }
    final views = [if (b.pretty != null) BodyView.pretty, BodyView.raw, if (b.json != null) BodyView.tree];
    final view = views.contains(c.view) ? c.view : views.first;
    final q = c.search.text.trim().toLowerCase();
    final full = view == BodyView.pretty ? b.pretty! : b.text;
    final shown = full.length > c.shownChars ? full.substring(0, c.shownChars) : full;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final n in notes) Padding(padding: const EdgeInsets.only(bottom: 8), child: n),
        DfChoiceChips<BodyView>(
          values: views,
          selected: view,
          label: (v) => switch (v) { BodyView.pretty => 'Pretty', BodyView.raw => 'Raw', BodyView.tree => 'Tree' },
          onSelected: c.setView,
        ),
        const SizedBox(height: 4),
        TextField(
          key: const ValueKey('api-response-search'),
          controller: c.search,
          decoration: InputDecoration(
            prefixIcon: const Icon(Icons.search_rounded),
            hintText: 'Find in response…',
            isDense: true,
            suffixText: q.isEmpty || view == BodyView.tree ? null : '${_count(full.toLowerCase(), q)} found',
          ),
          onChanged: (_) => c.update(),
        ),
        const SizedBox(height: 8),
        if (view == BodyView.tree)
          JsonTree(b.json, filter: q)
        else
          Container(
            decoration: BoxDecoration(color: context.df.surfaceMuted, borderRadius: BorderRadius.circular(DfTokens.rMedium)),
            padding: const EdgeInsets.all(8),
            child: SelectableText.rich(_highlight(context, shown, q, json: b.kind == 'json'), key: const ValueKey('api-response-body')),
          ),
        if (view != BodyView.tree && full.length > c.shownChars)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Wrap(
              spacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text('Showing ${Format.bytes(c.shownChars)} of ${Format.bytes(full.length)} characters.', style: context.tt.bodySmall),
                TextButton(onPressed: c.showMore, child: const Text('Show more')),
              ],
            ),
          ),
      ],
    );
  }

  static int _count(String hay, String q) {
    if (q.isEmpty) return 0;
    var n = 0;
    var i = hay.indexOf(q);
    while (i >= 0 && n < 100000) {
      n++;
      i = hay.indexOf(q, i + q.length);
    }
    return n;
  }

  /// Body text with JSON syntax colours and marked search matches.
  TextSpan _highlight(BuildContext context, String text, String q, {required bool json}) {
    final style = AppTheme.mono(context);
    final matches = matchRanges(text, [q]);
    if (!json) return highlightSpan(context, text, [q], style: style);
    final spans = <TextSpan>[];
    final mark = matchStyle(context);
    var m = 0;
    // Adds text[a..b) in [color], split where a search match starts or ends.
    void add(int a, int b, Color? color) {
      while (a < b) {
        while (m < matches.length && matches[m].$2 <= a) {
          m++;
        }
        final hit = m < matches.length ? matches[m] : null;
        final inside = hit != null && hit.$1 <= a;
        final end = hit == null || hit.$1 >= b ? b : (inside ? (hit.$2 < b ? hit.$2 : b) : hit.$1);
        spans.add(TextSpan(text: text.substring(a, end), style: inside ? mark : (color == null ? null : TextStyle(color: color))));
        a = end;
      }
    }

    var last = 0;
    for (final t in jsonTokens(text)) {
      final color = jsonColor(context, t.kind);
      if (color == null) continue;
      if (t.start > last) add(last, t.start, null);
      add(t.start, t.end, color);
      last = t.end;
    }
    if (last < text.length) add(last, text.length, null);
    return TextSpan(style: style, children: spans);
  }

  // ─────────────────────────────────────────── headers / cookies

  Widget _headers(BuildContext context, ResponsePanelController c) {
    if (r.headers.isEmpty) return Text(r.isHttp ? 'No response headers.' : 'No response (transport error).', style: context.tt.bodyMedium);
    final sensitive = r.headers.any((h) => maskedHeaderValue(h.key, h.value) != h.value);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (sensitive)
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Show sensitive values'),
            value: c.revealHeaders,
            onChanged: c.setRevealHeaders,
          ),
        for (final h in r.headers) DfKeyValue(h.key, c.revealHeaders ? h.value : maskedHeaderValue(h.key, h.value), mono: true, copyable: c.revealHeaders || maskedHeaderValue(h.key, h.value) == h.value),
      ],
    );
  }

  Widget _cookiesTab(BuildContext context) {
    final ws = ApiWorkspace.to;
    final jarOn = ws.isLoaded && ws.cookiesEnabled.value;
    final cookies = _cookies;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (cookies.isEmpty) Text('This response set no cookies.', style: context.tt.bodyMedium),
        for (final c in cookies)
          Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(c.name, style: context.tt.titleSmall),
                MaskedValue(c.value),
                Text(
                  [
                    'Domain ${c.domain}${c.hostOnly ? ' (host only)' : ''}',
                    'Path ${c.path}',
                    c.expires == null ? 'Session cookie' : 'Expires ${Format.dateTime(c.expires!)}',
                    if (c.secure) 'Secure',
                    if (c.httpOnly) 'HttpOnly',
                    if (c.sameSite != null) 'SameSite=${c.sameSite}',
                  ].join(' · '),
                  style: context.tt.bodySmall,
                ),
              ],
            ),
          ),
        const SizedBox(height: 4),
        DfBanner(
          jarOn
              ? 'Cookie jar on: matching cookies are sent with later requests.'
              : 'Cookie jar off: these cookies are not sent later. Turn it on in the request Settings tab.',
          tone: DfTone.info,
          action: jarOn ? 'Clear cookie jar' : null,
          onAction: jarOn
              ? () {
                  ApiLabService.to.cookies.clearScope(cookieScope ?? ApiLabService.to.cookieScopeFor(ws.activeEnvironment));
                  DfFeedback.toast('Cookies cleared');
                }
              : null,
        ),
      ],
    );
  }

  // ─────────────────────────────────────────── tests

  Widget _tests(BuildContext context) {
    final res = result;
    if (res == null || _testCount == 0) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text('No tests ran for this response.', style: context.tt.bodyMedium),
          if (res?.scriptsSkipped ?? false) const Padding(padding: EdgeInsets.only(top: 8), child: DfBanner('Scripts were skipped for this send.', tone: DfTone.warning)),
        ],
      );
    }
    DfTone toneA(AssertionOutcome o) => switch (o) {
          AssertionOutcome.passed => DfTone.success,
          AssertionOutcome.failed => DfTone.error,
          AssertionOutcome.error => DfTone.error,
          AssertionOutcome.skipped => DfTone.neutral,
        };
    DfTone toneT(ScriptTestStatus s) => switch (s) {
          ScriptTestStatus.passed => DfTone.success,
          ScriptTestStatus.failed => DfTone.error,
          ScriptTestStatus.error => DfTone.error,
        };
    String labelA(AssertionOutcome o) => switch (o) {
          AssertionOutcome.passed => 'Passed',
          AssertionOutcome.failed => 'Failed',
          AssertionOutcome.error => 'Error',
          AssertionOutcome.skipped => 'Skipped',
        };
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text('${res.passed} passed · ${res.failed} failed · ${res.errors} errors · ${res.skipped} skipped', style: context.tt.titleSmall),
        if (res.scriptsSkipped) const Padding(padding: EdgeInsets.only(top: 8), child: DfBanner('Scripts were skipped for this send (sent without scripts).', tone: DfTone.warning)),
        if (res.postScriptsSkipped) const Padding(padding: EdgeInsets.only(top: 8), child: DfBanner('Post-response scripts did not run because there was no HTTP response.', tone: DfTone.warning)),
        if (res.unpersistedEnvironmentChanges)
          const Padding(padding: EdgeInsets.only(top: 8), child: DfBanner('A script set environment variables, but no environment is active, so they were not saved.', tone: DfTone.warning)),
        if (res.assertions.isNotEmpty) const DfSectionHeader('Assertions', padding: EdgeInsets.fromLTRB(0, 12, 0, 6)),
        for (final a in res.assertions) _resultRow(context, a.name, labelA(a.status), toneA(a.status), a.message),
        if (res.tests.isNotEmpty) const DfSectionHeader('Script tests', padding: EdgeInsets.fromLTRB(0, 12, 0, 6)),
        for (final t in res.tests) _resultRow(context, t.name, switch (t.status) { ScriptTestStatus.passed => 'Passed', ScriptTestStatus.failed => 'Failed', ScriptTestStatus.error => 'Error' }, toneT(t.status), t.message),
        if (res.scripts.isNotEmpty) const DfSectionHeader('Scripts', padding: EdgeInsets.fromLTRB(0, 12, 0, 6)),
        for (final s in res.scripts) ...[
          _resultRow(context, '${s.unit.where} · ${s.unit.event.isPreRequest ? 'pre-request' : 'post-response'}', scriptOutcomeLabel(s.result.outcome),
              s.result.outcome == ScriptOutcome.completed ? DfTone.success : DfTone.error, [
            if (s.result.error != null) '${s.result.error}${s.result.errorLine == null ? '' : ' (line ${s.result.errorLine})'}',
            if (s.changedKeys.isNotEmpty) 'Changed: ${s.changedKeys.join(', ')}',
            if (!s.committed && s.result.outcome != ScriptOutcome.completed) 'Variable changes rolled back',
          ].join('\n')),
          for (final l in s.result.console.take(50))
            Padding(padding: const EdgeInsets.only(left: 12, bottom: 2), child: Text('${l.level.name}: ${l.text}', style: AppTheme.mono(context, size: 12))),
        ],
      ],
    );
  }

  Widget _resultRow(BuildContext context, String name, String label, DfTone tone, String? message) => Padding(
        padding: const EdgeInsets.only(bottom: 10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Wrap(
              spacing: 8,
              runSpacing: 4,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [DfStatusChip(label, tone: tone), Text(name, style: context.tt.bodyMedium)],
            ),
            if (message != null && message.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 2), child: Text(message, style: context.tt.bodySmall)),
          ],
        ),
      );

  // ─────────────────────────────────────────── details

  Widget _details(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        DfKeyValue('Method', r.method, copyable: false),
        DfKeyValue('Request URL', redactUrl(r.requestUrl), mono: true),
        if (r.finalUrl != r.requestUrl) DfKeyValue('Final URL', redactUrl(r.finalUrl), mono: true),
        DfKeyValue('Status', r.status == null ? 'No HTTP response' : '${r.status} ${r.reason ?? ''}'.trim(), copyable: false),
        DfKeyValue('Elapsed (monotonic)', '${r.elapsed.inMilliseconds} ms', copyable: false),
        DfKeyValue('Body size (decoded)', Format.bytes(r.bodyBytes), copyable: false),
        DfKeyValue('Wire size', r.wireBytes == null ? 'Unavailable (compressed or no Content-Length)' : Format.bytes(r.wireBytes!), copyable: false),
        DfKeyValue('Content type', r.contentType ?? 'None', copyable: false),
        DfKeyValue('Started', Format.dateTime(r.startedAt), copyable: false),
        DfKeyValue('Timing phases', 'Unavailable (DNS/connect/TLS phases are not exposed by the HTTP client)', copyable: false),
        if (r.redirects.isNotEmpty) ...[
          const DfSectionHeader('Redirects', padding: EdgeInsets.fromLTRB(0, 12, 0, 6)),
          for (final h in r.redirects)
            Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: Text(
                '${h.status} → ${h.method} ${redactUrl(h.to)}${h.crossOrigin ? ' (other origin)' : ''}${h.strippedCredentials ? ' · credentials removed' : ''}',
                style: AppTheme.mono(context, size: 12),
              ),
            ),
        ],
        if (r.warnings.isNotEmpty) ...[
          const DfSectionHeader('Warnings', padding: EdgeInsets.fromLTRB(0, 12, 0, 6)),
          for (final w in r.warnings) Padding(padding: const EdgeInsets.only(bottom: 6), child: DfBanner(w, tone: DfTone.warning)),
        ],
      ],
    );
  }
}

/// Local state of one [ResponsePanel]: selected tab and body view, search text, how much body text is
/// shown and whether sensitive headers are revealed.
class ResponsePanelController extends GetxController {
  ResponsePanelController(this._response);
  ApiResponseData _response;
  String tab = 'Body';
  BodyView view = BodyView.pretty;
  late final TextEditingController search;
  late BodyInfo body;
  int shownChars = bodyDisplayChunk;
  bool revealHeaders = false;

  @override
  void onInit() {
    super.onInit();
    search = TextEditingController();
    body = BodyInfo.of(_response);
  }

  /// A new response replaces the decoded body and resets Show more; tab, view and search stay.
  void sync(ApiResponseData response) {
    if (identical(_response, response)) return;
    _response = response;
    body = BodyInfo.of(response);
    shownChars = bodyDisplayChunk;
  }

  void setTab(String value) {
    tab = value;
    update();
  }

  void setView(BodyView value) {
    view = value;
    update();
  }

  void showMore() {
    shownChars += bodyDisplayChunk;
    update();
  }

  void setRevealHeaders(bool value) {
    revealHeaders = value;
    update();
  }

  @override
  void onClose() {
    search.dispose();
    super.onClose();
  }
}
