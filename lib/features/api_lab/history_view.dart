import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../app/routes/app_pages.dart';
import '../../core/services/logger.dart';
import '../../core/theme/app_theme.dart';
import '../../core/theme/tokens.dart';
import '../../core/utils/format.dart';
import '../../core/widgets/df_components.dart';
import '../../core/widgets/df_io.dart';
import '../../core/widgets/df_page.dart';
import 'data/api_history.dart';
import 'data/api_workspace.dart';
import 'logic/compare.dart';
import 'logic/http_types.dart';
import 'logic/model.dart';
import 'logic/runner.dart';
import 'runner_view.dart';
import 'service/api_lab_service.dart';
import 'widgets/api_widgets.dart';

/// Candidate for comparison: a saved response or the latest editor response.
class CompareCandidate {
  CompareCandidate(this.id, this.label, this.response);
  final String id;
  final String label;
  final ApiResponseData response;

  CompareSide side() => CompareSide(
        label: label,
        status: response.status,
        reason: response.reason,
        headers: response.headers,
        body: response.bodyPreview,
        totalBytes: response.bodyBytes,
        truncated: response.previewTruncated || response.bodyPreview.length < response.bodyBytes,
        contentType: response.contentType,
      );
}

/// API-S12 history (redacted metadata), saved responses with compare, and runner reports.
class HistoryController extends GetxController {
  final store = ApiHistoryStore.to;
  final ws = ApiWorkspace.to;
  final section = 'History'.obs;
  final selected = <String>[].obs;
  final ready = false.obs;

  @override
  void onInit() {
    super.onInit();
    Future.wait([store.ensureLoaded(), ws.ensureLoaded()]).then((_) => ready.value = true);
  }

  List<CompareCandidate> get candidates => [
        if (ApiLabService.to.lastResult.value?.response.isHttp ?? false)
          CompareCandidate('current', 'Current: ${ApiLabService.to.lastResult.value!.request.name}', ApiLabService.to.lastResult.value!.response),
        for (final s in store.savedResponses) CompareCandidate(s.id, '${s.name} · ${Format.dateTime(s.created)}', s.toResponseData()),
      ];

  void toggleSelect(String id) {
    if (selected.contains(id)) {
      selected.remove(id);
    } else {
      if (selected.length == 2) selected.removeAt(0);
      selected.add(id);
    }
  }

  void compare() {
    final all = candidates;
    final picked = [for (final id in selected) ?all.firstWhereOrNull((c) => c.id == id)];
    if (picked.length != 2) {
      DfFeedback.toast('Select exactly two responses', error: true);
      return;
    }
    Get.to<void>(() => ResponseCompareView(a: picked[0], b: picked[1]), routeName: '/api/history/compare');
  }

  Future<void> reopen(HistoryEntry e) async {
    if (e.requestId != null && ws.request(e.requestId) != null) {
      Get.toNamed<void>(PageNames.apiRequest, arguments: {'requestId': e.requestId});
      return;
    }
    // The request was not saved (or was deleted): reopen a new request from the redacted metadata.
    Get.toNamed<void>(PageNames.apiRequest, arguments: {'request': ApiRequest(name: e.name, method: e.method)..setRawUrl(e.url)});
  }

  Future<void> clearHistory() async {
    final ok = await DfFeedback.confirm('Clear history?', 'All ${store.history.length} history entries will be removed. Saved responses and runner reports are kept.', confirm: 'Clear', destructive: true);
    if (ok) await store.clearHistory();
  }

  Future<void> exportHistory() async {
    final json = const JsonEncoder.withIndent('  ').convert({
      'format': 'devfriend.api.history',
      'version': 1,
      'exportedAt': nowIso(),
      'entries': [for (final e in store.history) e.toJson()..remove('schema')],
    });
    await DfFeedback.shareBytes(utf8.encode(json), 'devfriend-api-history.json', mime: 'application/json');
  }
}

class HistoryBinding extends Bindings {
  @override
  void dependencies() => Get.lazyPut(() => HistoryController());
}

class HistoryView extends GetView<HistoryController> {
  const HistoryView({super.key});

  @override
  Widget build(BuildContext context) {
    final c = controller;
    return Obx(() {
      c.store.revision.value;
      final sec = c.section.value;
      return DfPage(
        title: 'History & responses',
        toolId: 'api.history',
        bottom: sec == 'Saved' && c.selected.length == 2
            ? DfPrimaryBar(children: [FilledButton.icon(key: const ValueKey('api-compare'), onPressed: c.compare, icon: const Icon(Icons.compare_arrows_rounded), label: const Text('Compare 2'))])
            : null,
        body: !c.ready.value
            ? const Padding(padding: EdgeInsets.all(32), child: Center(child: CircularProgressIndicator()))
            : Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  DfChoiceChips<String>(values: const ['History', 'Saved', 'Runner reports'], selected: sec, label: (s) => s == 'Saved' ? 'Saved responses' : s, onSelected: (s) => c.section.value = s),
                  const SizedBox(height: 12),
                  ...switch (sec) {
                    'Saved' => _saved(context),
                    'Runner reports' => _runs(context),
                    _ => _history(context),
                  },
                ],
              ),
      );
    });
  }

  List<Widget> _history(BuildContext context) {
    final c = controller;
    final h = c.store.history;
    return [
      Row(children: [
        Expanded(child: Text('Local redacted history · ${h.length} entries · kept 30 days, max $historyMaxEntries', style: context.tt.bodySmall)),
        if (h.isNotEmpty) TextButton(onPressed: c.clearHistory, child: const Text('Clear')),
      ]),
      if (!c.ws.historyEnabled.value) const Padding(padding: EdgeInsets.only(bottom: 8), child: DfBanner('History recording is off (request Settings tab).', tone: DfTone.info)),
      if (h.isEmpty)
        DfEmptyState(icon: Icons.history_rounded, title: 'No request history', message: 'Requests you send appear here as redacted metadata (no bodies or secrets).', action: 'New request', onAction: () => Get.toNamed<void>(PageNames.apiRequest))
      else ...[
        DfListGroup(children: [
          for (final e in h.take(200))
            ListTile(
              contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
              title: Wrap(spacing: 8, runSpacing: 4, crossAxisAlignment: WrapCrossAlignment.center, children: [
                MethodBadge(e.method),
                Text(e.name, style: context.tt.titleSmall),
                DfStatusChip(e.statusLabel, tone: e.status == null ? DfTone.error : (e.status! < 400 ? DfTone.success : DfTone.warning)),
              ]),
              subtitle: Text('${e.url}\n${Format.relative(e.created)} · ${e.durationMs} ms · ${Format.bytes(e.bodyBytes)}', style: context.tt.bodySmall, maxLines: 3, overflow: TextOverflow.ellipsis),
              onTap: () => _historySheet(context, e),
            ),
        ]),
        const SizedBox(height: 12),
        OutlinedButton.icon(onPressed: c.exportHistory, icon: const Icon(Icons.ios_share_rounded), label: const Text('Export redacted metadata')),
      ],
    ];
  }

  void _historySheet(BuildContext context, HistoryEntry e) {
    final c = controller;
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (s) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(e.name, style: s.tt.titleMedium),
              const SizedBox(height: 8),
              Text('${e.method} ${e.url}', style: AppTheme.mono(s)),
              const SizedBox(height: 4),
              Text('${e.statusLabel} · ${e.durationMs} ms · ${Format.bytes(e.bodyBytes)} · ${Format.dateTime(e.created)}', style: s.tt.bodySmall),
              const SizedBox(height: 4),
              Text('History keeps redacted metadata only; the response body was not stored.', style: s.tt.bodySmall),
              const SizedBox(height: 12),
              FilledButton(
                onPressed: () {
                  Navigator.pop(s);
                  c.reopen(e);
                },
                child: Text(e.requestId != null && c.ws.request(e.requestId) != null ? 'Open request' : 'Reopen as new request'),
              ),
              TextButton(
                onPressed: () async {
                  Navigator.pop(s);
                  await c.store.deleteHistory(e.id);
                },
                child: const Text('Delete entry'),
              ),
            ],
          ),
        ),
      ),
    );
  }

  List<Widget> _saved(BuildContext context) {
    final c = controller;
    final cands = c.candidates;
    return [
      Text('Saved responses are stored encrypted (body up to 2 MB). Select two to compare.', style: context.tt.bodySmall),
      const SizedBox(height: 8),
      if (cands.isEmpty)
        const DfEmptyState(icon: Icons.bookmarks_outlined, title: 'No saved responses', message: 'Use Save in a response to keep it here and compare it later.')
      else
        DfListGroup(children: [
          for (final cand in cands)
            CheckboxListTile(
              key: ValueKey('api-saved-${cand.id}'),
              value: c.selected.contains(cand.id),
              onChanged: (_) => c.toggleSelect(cand.id),
              controlAffinity: ListTileControlAffinity.leading,
              title: Text(cand.label, style: context.tt.titleSmall),
              subtitle: Text('${cand.response.status ?? '-'} · ${Format.bytes(cand.response.bodyBytes)} · ${redactedShort(cand.response.requestUrl)}', style: context.tt.bodySmall),
              secondary: cand.id == 'current'
                  ? null
                  : PopupMenuButton<String>(
                      tooltip: 'Saved response actions',
                      onSelected: (a) async {
                        if (a == 'open') Get.toNamed<void>(PageNames.apiResponse, arguments: {'savedId': cand.id});
                        if (a == 'delete' && await DfFeedback.confirm('Delete saved response?', '"${cand.label}" will be deleted.', confirm: 'Delete', destructive: true)) {
                          c.selected.remove(cand.id);
                          await c.store.deleteSaved(cand.id);
                        }
                      },
                      itemBuilder: (_) => const [
                        PopupMenuItem(value: 'open', child: Text('Open')),
                        PopupMenuItem(value: 'delete', child: Text('Delete')),
                      ],
                    ),
            ),
        ]),
    ];
  }

  List<Widget> _runs(BuildContext context) {
    final c = controller;
    final runs = c.store.runs;
    return [
      Row(children: [
        Expanded(child: Text('Last $runnerMaxRuns runner summaries (redacted).', style: context.tt.bodySmall)),
        if (runs.isNotEmpty)
          TextButton(
            onPressed: () async {
              if (await DfFeedback.confirm('Clear runner reports?', 'All stored runner summaries will be removed.', confirm: 'Clear', destructive: true)) await c.store.clearRuns();
            },
            child: const Text('Clear'),
          ),
      ]),
      if (runs.isEmpty)
        DfEmptyState(icon: Icons.playlist_play_rounded, title: 'No runner reports', message: 'Run a collection to see its summary here.', action: 'Open runner', onAction: () => Get.toNamed<void>(PageNames.apiRunner))
      else
        DfListGroup(children: [
          for (final r in runs)
            DfTile(
              title: r.name,
              subtitle: '${runnerStatusLabel(r.summary.status)} · ${r.summary.totals.requests}/${r.summary.plannedRequests} sent · ${r.summary.totals.passed} passed, ${r.summary.totals.failed} failed · ${Format.relative(r.summary.startedAt)}',
              icon: Icons.playlist_add_check_rounded,
              module: 'API',
              onTap: () => _runSheet(context, r),
            ),
        ]),
    ];
  }

  void _runSheet(BuildContext context, RunnerRun run) {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (s) => SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(s).height * 0.85),
          child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
            shrinkWrap: true,
            children: [
              Text(run.name, style: s.tt.titleMedium),
              Text('${runnerStatusLabel(run.summary.status)} · ${Format.dateTime(run.summary.startedAt)}', style: s.tt.bodySmall),
              if (run.summary.status == RunnerStatus.interrupted)
                const Padding(padding: EdgeInsets.only(top: 8), child: DfBanner('This run did not finish (the app was closed or stopped). It is never resumed automatically.', tone: DfTone.warning)),
              const SizedBox(height: 8),
              Wrap(spacing: 8, children: [
                OutlinedButton(onPressed: () => DfFeedback.shareBytes(utf8.encode(runnerReportJson(run.summary, name: run.name)), 'devfriend-run.json', mime: 'application/json'), child: const Text('JSON report')),
                OutlinedButton(onPressed: () => DfFeedback.shareBytes(utf8.encode(runnerReportCsv(run.summary)), 'devfriend-run.csv', mime: 'text/csv'), child: const Text('CSV report')),
                TextButton(
                  onPressed: () async {
                    Navigator.pop(s);
                    await controller.store.deleteRun(run.id);
                  },
                  child: const Text('Delete'),
                ),
              ]),
              const SizedBox(height: 8),
              for (final r in run.summary.results.take(200)) RunnerResultTile(r),
            ],
          ),
        ),
      ),
    );
  }
}

String redactedShort(String url) => url.length > 80 ? '${url.substring(0, 80)}…' : url;

/// Response comparison (API-14): status and headers separately; JSON structural diff (object keys in any
/// order, arrays by index) or a line diff for text; size and hash only for binary.
class ResponseCompareView extends StatefulWidget {
  const ResponseCompareView({super.key, required this.a, required this.b});
  final CompareCandidate a;
  final CompareCandidate b;

  @override
  State<ResponseCompareView> createState() => _ResponseCompareViewState();
}

class _ResponseCompareViewState extends State<ResponseCompareView> {
  bool _ignoreWs = false;
  final _ignorePaths = TextEditingController();
  CompareResult? _result;
  String? _error;
  bool _busy = true;

  @override
  void initState() {
    super.initState();
    _run();
  }

  @override
  void dispose() {
    _ignorePaths.dispose();
    super.dispose();
  }

  Future<void> _run() async {
    setState(() => _busy = true);
    try {
      final paths = _ignorePaths.text.split(',').map((s) => s.trim()).where((s) => s.isNotEmpty).toSet();
      final a = widget.a.side();
      final b = widget.b.side();
      final big = a.body.length + b.body.length > 256 * 1024;
      final r = big
          ? await compareResponsesAsync(a, b, ignoreWhitespace: _ignoreWs, ignoreJsonPaths: paths)
          : compareResponses(a, b, ignoreWhitespace: _ignoreWs, ignoreJsonPaths: paths);
      if (mounted) {
        setState(() {
          _result = r;
          _error = null;
        });
      }
    } catch (e) {
      Logger.logs('Compare failed: $e');
      if (mounted) setState(() => _error = 'The responses could not be compared: $e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  String _kind(ChangeKind k) => switch (k) {
        ChangeKind.added => 'Added',
        ChangeKind.removed => 'Removed',
        ChangeKind.changed => 'Changed',
        ChangeKind.typeChanged => 'Type changed',
      };

  @override
  Widget build(BuildContext context) {
    final r = _result;
    return DfPage(
      title: 'Compare responses',
      toolId: 'api.history',
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text('A: ${widget.a.label}\nB: ${widget.b.label}', style: context.tt.bodySmall),
          SwitchListTile(contentPadding: EdgeInsets.zero, title: const Text('Ignore whitespace (text)'), value: _ignoreWs, onChanged: (v) {
            _ignoreWs = v;
            _run();
          }),
          TextField(controller: _ignorePaths, decoration: const InputDecoration(labelText: r'Ignore JSON paths (comma separated, e.g. $.meta.time)', isDense: true), onSubmitted: (_) => _run()),
          const SizedBox(height: 12),
          if (_busy) const LinearProgressIndicator(),
          if (_error != null) DfBanner(_error!, tone: DfTone.error),
          if (r != null) ...[
            DfBanner(r.identical ? 'Status, headers and body are identical under these options.' : 'Differences found.', tone: r.identical ? DfTone.success : DfTone.warning),
            for (final l in r.limitations) Padding(padding: const EdgeInsets.only(top: 8), child: DfBanner(l, tone: DfTone.warning, title: 'Limitation')),
            for (final n in r.notes) Padding(padding: const EdgeInsets.only(top: 8), child: Text(n, style: context.tt.bodySmall)),
            const DfSectionHeader('Status'),
            Text(r.statusEqual ? 'Same: ${r.statusA ?? '-'}' : 'A ${r.statusA ?? '-'} ${r.reasonA ?? ''} → B ${r.statusB ?? '-'} ${r.reasonB ?? ''}', style: context.tt.bodyMedium),
            DfSectionHeader('Headers (${r.headerChanges.length} differences)'),
            for (final h in r.headerChanges)
              Padding(
                padding: const EdgeInsets.only(bottom: 6),
                child: Text('${_kind(h.kind)} ${h.name}: ${h.before.map((v) => maskedHeaderValue(h.name, v)).join(', ')} → ${h.after.map((v) => maskedHeaderValue(h.name, v)).join(', ')}', style: AppTheme.mono(context, size: 12)),
              ),
            DfSectionHeader('Body (${switch (r.mode) { BodyCompareMode.json => 'JSON structure', BodyCompareMode.text => 'text lines', BodyCompareMode.binary => 'binary', BodyCompareMode.empty => 'empty' }})'),
            Text('Size A ${Format.bytes(r.sizeA)} · B ${Format.bytes(r.sizeB)}${r.bodyEqual ? ' · equal' : ''}', style: context.tt.bodySmall),
            if (r.mode == BodyCompareMode.binary) Text('SHA-256 A ${r.sha256A}\nSHA-256 B ${r.sha256B}', style: AppTheme.mono(context, size: 11)),
            if (r.mode == BodyCompareMode.json) ...[
              Text('Object keys compared regardless of order; arrays compared by position.', style: context.tt.bodySmall),
              for (final ch in r.jsonChanges.take(500)) _jsonChange(context, ch, false),
              if (r.ignoredChanges.isNotEmpty) ...[
                DfSectionHeader('Ignored paths (${r.ignoredChanges.length})'),
                for (final ch in r.ignoredChanges.take(200)) _jsonChange(context, ch, true),
              ],
            ],
            if (r.mode == BodyCompareMode.text) ...[
              Text('+${r.addedLines} / -${r.removedLines} lines${r.lineDiffComputed ? '' : ' (line diff skipped: too large)'}', style: context.tt.bodySmall),
              const SizedBox(height: 6),
              Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(color: context.df.surfaceMuted, borderRadius: BorderRadius.circular(DfTokens.rMedium)),
                child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                  for (final l in r.lines.where((l) => l.kind != DiffKind.same).take(1000))
                    Container(
                      color: l.kind == DiffKind.added ? context.df.successBg : context.df.errorBg,
                      child: Text('${l.kind == DiffKind.added ? '+' : '-'} ${l.text}', style: AppTheme.mono(context, size: 12)),
                    ),
                ]),
              ),
            ],
          ],
        ],
      ),
    );
  }

  Widget _jsonChange(BuildContext context, JsonChange ch, bool ignored) => Padding(
        padding: const EdgeInsets.only(top: 6),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Wrap(spacing: 6, crossAxisAlignment: WrapCrossAlignment.center, children: [
              DfStatusChip(_kind(ch.kind), tone: ignored ? DfTone.neutral : (ch.kind == ChangeKind.added ? DfTone.success : (ch.kind == ChangeKind.removed ? DfTone.error : DfTone.warning))),
              Text(ch.path, style: AppTheme.mono(context, size: 12)),
            ]),
            Text('${ch.before ?? '—'} → ${ch.after ?? '—'}', style: AppTheme.mono(context, size: 12)),
          ],
        ),
      );
}
