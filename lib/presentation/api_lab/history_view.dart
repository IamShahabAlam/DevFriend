import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../routes/app_pages.dart';
import '../../app/utils/custom_functions/logger.dart';
import '../../app/config/app_theme.dart';
import '../../app/config/tokens.dart';
import '../../app/utils/custom_functions/format.dart';
import '../../app/utils/custom_widgets/df_components.dart';
import '../../app/utils/custom_widgets/df_io.dart';
import '../../app/utils/custom_widgets/df_local.dart';
import '../../app/utils/custom_widgets/df_page.dart';
import '../../data/repositories/api_lab/api_history.dart';
import '../../data/repositories/api_lab/api_workspace.dart';
import '../../domain/api_lab/compare.dart';
import '../../domain/api_lab/http_types.dart';
import '../../domain/api_lab/model.dart';
import '../../domain/api_lab/runner.dart';
import 'runner_view.dart';
import '../../data/services/api_lab/api_lab_service.dart';
import 'widgets/api_widgets.dart';
import 'widgets/variable_fields.dart';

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
  final search = TextEditingController();
  final query = ''.obs;

  @override
  void onInit() {
    super.onInit();
    Future.wait([store.ensureLoaded(), ws.ensureLoaded()]).then((_) => ready.value = true);
  }

  @override
  void onClose() {
    search.dispose();
    super.onClose();
  }

  /// History entries whose name, URL, method or status contains every search term.
  List<HistoryEntry> get visibleHistory {
    final terms = searchTerms(query.value);
    return [
      for (final e in store.history)
        if (terms.every('${e.method} ${e.name} ${e.url} ${e.statusLabel}'.toLowerCase().contains)) e,
    ];
  }

  void clearSearch() {
    search.clear();
    query.value = '';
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
    final shown = c.visibleHistory;
    return [
      if (h.isNotEmpty)
        Row(children: [
          Expanded(
            child: TextField(
              key: const ValueKey('api-history-search'),
              controller: c.search,
              onChanged: (v) => c.query.value = v,
              textInputAction: TextInputAction.search,
              decoration: InputDecoration(
                hintText: 'Search name, URL, method or status',
                prefixIcon: const Icon(Icons.search_rounded),
                suffixIcon: c.query.value.isEmpty ? null : IconButton(tooltip: 'Clear search', icon: const Icon(Icons.clear_rounded), onPressed: c.clearSearch),
              ),
            ),
          ),
          IconButton(tooltip: 'Export history (no secrets)', icon: const Icon(Icons.ios_share_rounded), onPressed: c.exportHistory),
          IconButton(tooltip: 'Clear history', icon: const Icon(Icons.delete_sweep_outlined), onPressed: c.clearHistory),
        ]),
      if (h.isNotEmpty) const SizedBox(height: 8),
      if (!c.ws.historyEnabled.value) const Padding(padding: EdgeInsets.only(bottom: 8), child: DfBanner('History recording is off (request Settings tab).', tone: DfTone.info)),
      if (h.isEmpty)
        DfEmptyState(icon: Icons.history_rounded, title: 'No request history', message: 'Requests you send appear here as redacted metadata (no bodies or secrets).', action: 'New request', onAction: () => Get.toNamed<void>(PageNames.apiRequest))
      else if (shown.isEmpty)
        DfEmptyState(icon: Icons.search_off_rounded, title: 'No matching history', message: 'Nothing matches “${c.query.value}”.', action: 'Clear search', onAction: c.clearSearch)
      else ...[
        DfListGroup(children: [
          for (final e in shown.take(200))
            ListTile(
              contentPadding: const EdgeInsets.symmetric(horizontal: 12),
              title: Wrap(spacing: 8, runSpacing: 4, crossAxisAlignment: WrapCrossAlignment.center, children: [
                MethodBadge(e.method),
                Text(e.name, style: context.tt.titleSmall),
                DfStatusChip(e.statusLabel, tone: e.status == null ? DfTone.error : (e.status! < 400 ? DfTone.success : DfTone.warning)),
              ]),
              subtitle: Text.rich(
                TextSpan(children: [
                  highlightSpan(context, e.url, searchTerms(c.query.value), style: context.tt.bodySmall),
                  TextSpan(text: '\n${Format.relative(e.created)} · ${e.durationMs} ms · ${Format.bytes(e.bodyBytes)}', style: context.tt.bodySmall),
                ]),
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
              ),
              onTap: () => _historySheet(context, e),
            ),
        ]),
        const SizedBox(height: 8),
        Text('${shown.length} of ${h.length} · kept 30 days, max $historyMaxEntries · no bodies or secrets', style: context.tt.bodySmall),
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
      Text('Select two to compare.', style: context.tt.bodySmall),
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
class ResponseCompareView extends StatelessWidget {
  const ResponseCompareView({super.key, required this.a, required this.b});
  final CompareCandidate a;
  final CompareCandidate b;

  String _kind(ChangeKind k) => switch (k) {
        ChangeKind.added => 'Added',
        ChangeKind.removed => 'Removed',
        ChangeKind.changed => 'Changed',
        ChangeKind.typeChanged => 'Type changed',
      };

  @override
  Widget build(BuildContext context) {
    return DfLocal<ResponseCompareController>(create: () => ResponseCompareController(a, b), builder: (c) => _body(context, c));
  }

  Widget _body(BuildContext context, ResponseCompareController c) {
    final r = c.result;
    return DfPage(
      title: 'Compare responses',
      toolId: 'api.history',
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text('A: ${a.label}\nB: ${b.label}', style: context.tt.bodySmall),
          SwitchListTile(contentPadding: EdgeInsets.zero, title: const Text('Ignore whitespace (text)'), value: c.ignoreWs, onChanged: (v) {
            c.ignoreWs = v;
            c.run();
          }),
          TextField(controller: c.ignorePaths, decoration: const InputDecoration(labelText: r'Ignore JSON paths (comma separated, e.g. $.meta.time)', isDense: true), onSubmitted: (_) => c.run()),
          const SizedBox(height: 12),
          if (c.busy) const LinearProgressIndicator(),
          if (c.error != null) DfBanner(c.error!, tone: DfTone.error),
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

/// Local state of [ResponseCompareView]: the comparison options and the latest result.
class ResponseCompareController extends GetxController {
  ResponseCompareController(this.a, this.b);
  final CompareCandidate a;
  final CompareCandidate b;
  bool ignoreWs = false;
  late final TextEditingController ignorePaths;
  CompareResult? result;
  String? error;
  bool busy = true;

  @override
  void onInit() {
    super.onInit();
    ignorePaths = TextEditingController();
    run();
  }

  @override
  void onClose() {
    ignorePaths.dispose();
    super.onClose();
  }

  /// Compares the two responses with the current options (off the UI isolate for large bodies).
  Future<void> run() async {
    busy = true;
    update();
    try {
      final paths = ignorePaths.text.split(',').map((s) => s.trim()).where((s) => s.isNotEmpty).toSet();
      final sa = a.side();
      final sb = b.side();
      final big = sa.body.length + sb.body.length > 256 * 1024;
      final r = big
          ? await compareResponsesAsync(sa, sb, ignoreWhitespace: ignoreWs, ignoreJsonPaths: paths)
          : compareResponses(sa, sb, ignoreWhitespace: ignoreWs, ignoreJsonPaths: paths);
      if (!isClosed) {
        result = r;
        error = null;
        update();
      }
    } catch (e) {
      Logger.logs('Compare failed: $e');
      if (!isClosed) {
        error = 'The responses could not be compared: $e';
        update();
      }
    } finally {
      if (!isClosed) {
        busy = false;
        update();
      }
    }
  }
}
