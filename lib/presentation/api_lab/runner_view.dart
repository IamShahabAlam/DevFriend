import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../app/utils/custom_functions/logger.dart';
import '../../app/config/tokens.dart';
import '../../app/utils/custom_widgets/df_components.dart';
import '../../app/utils/custom_widgets/df_io.dart';
import '../../app/utils/custom_widgets/df_page.dart';
import '../../data/repositories/api_lab/api_history.dart';
import '../../data/repositories/api_lab/api_workspace.dart';
import '../../domain/api_lab/model.dart';
import '../../domain/api_lab/request_builder.dart';
import '../../domain/api_lab/runner.dart';
import '../../data/services/api_lab/api_lab_service.dart';
import 'widgets/api_widgets.dart';

enum RunnerPhase { setup, running, done }

/// API-S10 / S11 collection runner: setup, confirmation with exact count, hosts and non-idempotent methods,
/// strictly sequential execution with cancel, summary and redacted JSON/CSV export.
class RunnerController extends GetxController {
  final ws = ApiWorkspace.to;
  final svc = ApiLabService.to;

  final ready = false.obs;
  final collectionId = RxnString();
  final folderId = RxnString();
  final order = <String>[].obs;
  final selected = <String>{}.obs;
  final iterations = 1.0.obs;
  final delaySeconds = 0.0.obs;
  final stopOnError = false.obs;
  final runWithoutScripts = false.obs;
  final data = Rxn<RunnerData>();
  final dataName = RxnString();
  final phase = RunnerPhase.setup.obs;
  final done = 0.obs;
  final totalSteps = 0.obs;
  final current = RxnString();
  final results = <RunnerStepResult>[].obs;
  final summary = Rxn<RunnerSummary>();
  RunnerCancel? _cancel;
  String? _runId;

  @override
  void onInit() {
    super.onInit();
    _init();
  }

  Future<void> _init() async {
    await ws.ensureLoaded();
    final args = Get.arguments is Map ? Get.arguments as Map : const {};
    final cid = args['collectionId'] as String? ?? (ws.collections.isEmpty ? null : ws.collections.first.id);
    folderId.value = args['folderId'] as String?;
    setCollection(cid, keepFolder: true);
    ready.value = true;
  }

  ApiCollection? get collection => ws.collection(collectionId.value);

  void setCollection(String? id, {bool keepFolder = false}) {
    collectionId.value = id;
    if (!keepFolder) folderId.value = null;
    if (id == null) {
      order.clear();
      selected.clear();
      return;
    }
    final nodes = <RunnerNode>[
      for (final f in ws.allFolders.where((f) => f.collectionId == id)) RunnerNode(id: f.id, parentId: f.parentId, isFolder: true, order: f.order),
      for (final r in ws.allRequests.where((r) => r.collectionId == id)) RunnerNode(id: r.id, parentId: r.folderId, isFolder: false, order: r.order),
    ];
    order.assignAll(runnerOrder(collectionId: id, folderId: folderId.value, nodes: nodes));
    selected
      ..clear()
      ..addAll(order);
  }

  void clearFolder() {
    folderId.value = null;
    setCollection(collectionId.value, keepFolder: true);
  }

  void toggle(String id) => selected.contains(id) ? selected.remove(id) : selected.add(id);

  void move(int i, int delta) {
    final j = i + delta;
    if (j < 0 || j >= order.length) return;
    final x = order.removeAt(i);
    order.insert(j, x);
  }

  bool get collectionHasScripts {
    final c = collection;
    if (c == null) return false;
    return c.events.any((e) => e.hasCode) ||
        ws.allFolders.any((f) => f.collectionId == c.id && f.events.any((e) => e.hasCode)) ||
        ws.allRequests.any((r) => r.collectionId == c.id && r.events.any((e) => e.hasCode));
  }

  Future<void> pickData() async {
    try {
      final r = await FilePicker.platform.pickFiles(withData: true, type: FileType.any);
      final f = r?.files.single;
      if (f == null) return;
      final bytes = f.bytes ?? (f.path == null ? null : await File(f.path!).readAsBytes());
      if (bytes == null) return;
      setData(utf8.decode(bytes, allowMalformed: true), f.name);
    } on RunnerDataException catch (e) {
      DfFeedback.toast(e.message, error: true);
    } catch (e) {
      Logger.logs('Runner data pick failed: $e');
      DfFeedback.toast('The data file could not be read', error: true);
    }
  }

  /// Parses a CSV/JSON data file (throws [RunnerDataException]).
  void setData(String text, String name) {
    final d = parseRunnerData(text, fileName: name);
    data.value = d;
    dataName.value = name;
    if (d.rows.isNotEmpty) iterations.value = d.rows.length.clamp(1, 100).toDouble();
  }

  List<String> get runIds => [for (final id in order) if (selected.contains(id)) id];

  /// Builds the confirmation list: exact count, hosts, plain-HTTP hosts and non-idempotent requests.
  Future<List<String>> previewLines() async {
    final ids = runIds;
    final hosts = <String>{};
    final plain = <String>{};
    final unsafe = <String>[];
    for (final id in ids) {
      final r = await ws.hydratedRequest(id);
      if (r == null) continue;
      final p = await svc.plan(r);
      final h = p.preflight.host;
      if (h != null && h.isNotEmpty) {
        hosts.add(h);
        if (p.preflight.scheme == 'http') plain.add(h);
      } else {
        hosts.add('(unresolved: ${r.name})');
      }
      if (isNonIdempotent(r.method)) unsafe.add('${r.method} ${r.name}');
    }
    final it = iterations.value.round();
    return [
      '${ids.length} request${ids.length == 1 ? '' : 's'} × $it iteration${it == 1 ? '' : 's'} = ${ids.length * it} sends, one at a time',
      'Hosts: ${hosts.join(', ')}',
      if (plain.isNotEmpty) 'Plain HTTP (unencrypted): ${plain.join(', ')}',
      if (unsafe.isNotEmpty) 'Not idempotent (may change server data): ${unsafe.take(10).join('; ')}${unsafe.length > 10 ? ' and ${unsafe.length - 10} more' : ''}',
      if (collectionHasScripts && !(collection?.scriptsEnabled ?? false)) 'Scripts are disabled for this collection: requests run without them',
      if (data.value != null) 'Data rows: ${data.value!.rows.length} (${dataName.value})',
      if (delaySeconds.value > 0) 'Delay: ${delaySeconds.value.round()} s between requests',
      stopOnError.value ? 'Stops at the first error' : 'Continues after errors',
    ];
  }

  Future<void> start() async {
    final ids = runIds;
    if (ids.isEmpty) {
      DfFeedback.toast('Select at least one request', error: true);
      return;
    }
    if (collectionHasScripts && !(collection?.scriptsEnabled ?? false) && !runWithoutScripts.value) {
      DfFeedback.toast('Confirm "Run without scripts" or enable scripts for this collection', error: true);
      return;
    }
    try {
      final lines = await previewLines();
      final ok = await confirmList('Run requests?', 'These requests are actually sent from this phone. Server-side effects cannot be undone by cancelling.', lines, confirm: 'Run');
      if (!ok) return;
      await _run(ids);
    } catch (e) {
      Logger.logs('Runner start failed: $e');
      DfFeedback.toast('The run could not be started', error: true);
      phase.value = RunnerPhase.setup;
    }
  }

  Future<void> _run(List<String> ids) async {
    final config = RunnerConfig(
      requestIds: ids,
      iterations: iterations.value.round(),
      data: data.value?.rows ?? const [],
      delay: Duration(seconds: delaySeconds.value.round()),
      stopOnError: stopOnError.value,
    );
    final runScripts = collection?.scriptsEnabled ?? false;
    results.clear();
    summary.value = null;
    done.value = 0;
    totalSteps.value = config.total;
    phase.value = RunnerPhase.running;
    final cancel = _cancel = RunnerCancel();
    final name = collection?.name ?? 'Run';
    try {
      final placeholder = RunnerSummary(status: RunnerStatus.interrupted, totals: const RunnerTotals(), results: const [], startedAt: DateTime.now().toUtc(), plannedRequests: config.total, iterations: config.iterations);
      _runId = (await ApiHistoryStore.to.saveRun(name, placeholder)).id;
    } catch (e) {
      Logger.logs('Runner placeholder failed: $e');
    }
    Future<RunnerStepResult> step(String id, int iteration, Map<String, String> row, RunnerCancel c) async {
      final r = await ws.hydratedRequest(id);
      if (r == null) {
        return RunnerStepResult(requestId: id, name: 'Deleted request', method: '-', url: '', iteration: iteration, errorKind: 'blocked', error: 'The request was deleted.');
      }
      final token = CancelToken();
      void onCancel() => token.cancel('Run cancelled');
      c.onCancel(onCancel);
      try {
        final res = await svc.execute(r, overrides: const PreflightOverrides(allowPlainHttp: true), runScripts: runScripts, cancel: token, data: row, iteration: iteration, iterationCount: config.iterations);
        return res.toStep(iteration: iteration);
      } finally {
        c.removeOnCancel(onCancel);
      }
    }

    await for (final ev in runSequential(config, step, cancel: cancel)) {
      switch (ev.type) {
        case RunnerEventType.started:
          break;
        case RunnerEventType.stepStarted:
          current.value = ws.request(ev.requestId)?.name ?? ev.requestId;
        case RunnerEventType.stepFinished:
          if (ev.result != null) results.add(ev.result!);
          done.value = ev.index + 1;
        case RunnerEventType.finished:
          summary.value = ev.summary;
      }
    }
    current.value = null;
    _cancel = null;
    final s = summary.value;
    if (s != null && _runId != null) {
      try {
        await ApiHistoryStore.to.updateRun(_runId!, s);
      } catch (e) {
        Logger.logs('Runner summary save failed: $e');
      }
    }
    phase.value = RunnerPhase.done;
  }

  void cancelRun() => _cancel?.cancel();

  Future<void> export({required bool csv}) async {
    final s = summary.value;
    if (s == null) return;
    final name = collection?.name ?? 'run';
    final safe = name.replaceAll(RegExp(r'[^A-Za-z0-9._-]+'), '_');
    final text = csv ? runnerReportCsv(s) : runnerReportJson(s, name: name);
    await DfFeedback.shareBytes(utf8.encode(text), 'devfriend-run-$safe.${csv ? 'csv' : 'json'}', mime: csv ? 'text/csv' : 'application/json');
  }

  void again() {
    phase.value = RunnerPhase.setup;
    results.clear();
    summary.value = null;
  }

  @override
  void onClose() {
    _cancel?.cancel();
    super.onClose();
  }
}

class RunnerBinding extends Bindings {
  @override
  void dependencies() => Get.lazyPut(() => RunnerController());
}

String runnerStatusLabel(RunnerStatus s) => switch (s) {
      RunnerStatus.running => 'Running',
      RunnerStatus.completed => 'Completed',
      RunnerStatus.cancelled => 'Cancelled',
      RunnerStatus.stopped => 'Stopped on error',
      RunnerStatus.interrupted => 'Interrupted / incomplete',
    };

class RunnerView extends GetView<RunnerController> {
  const RunnerView({super.key});

  @override
  Widget build(BuildContext context) {
    final c = controller;
    return Obx(() {
      final phase = c.phase.value;
      return PopScope(
        canPop: phase != RunnerPhase.running,
        onPopInvokedWithResult: (didPop, _) async {
          if (didPop) return;
          final ok = await DfFeedback.confirm('Stop the run?', 'Remaining requests will not be sent. The current request is cancelled if possible.', confirm: 'Stop run', destructive: true);
          if (ok) c.cancelRun();
        },
        child: DfPage(
          title: 'Collection runner',
          toolId: 'api.runner',
          bottom: !c.ready.value || c.collection == null
              ? null
              : switch (phase) {
                  RunnerPhase.setup => DfPrimaryBar(children: [
                      FilledButton.icon(
                        key: const ValueKey('api-run-start'),
                        style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(48)),
                        onPressed: c.start,
                        icon: const Icon(Icons.play_arrow_rounded),
                        label: Text('Run ${c.runIds.length * c.iterations.value.round()}'),
                      ),
                    ]),
                  RunnerPhase.running => DfPrimaryBar(children: [
                      FilledButton.icon(
                        key: const ValueKey('api-run-cancel'),
                        style: FilledButton.styleFrom(backgroundColor: context.df.error, foregroundColor: context.cs.onError, minimumSize: const Size.fromHeight(48)),
                        onPressed: c.cancelRun,
                        icon: const Icon(Icons.stop_rounded),
                        label: const Text('Cancel run'),
                      ),
                    ]),
                  RunnerPhase.done => DfPrimaryBar(children: [
                      OutlinedButton(onPressed: c.again, child: const Text('Run again')),
                      FilledButton(onPressed: () => c.export(csv: false), child: const Text('Export JSON')),
                    ]),
                },
          body: !c.ready.value
              ? const Padding(padding: EdgeInsets.all(32), child: Center(child: CircularProgressIndicator()))
              : c.collection == null
                  ? const DfEmptyState(icon: Icons.playlist_remove_rounded, title: 'No collections', message: 'Import or create a collection to run its requests.')
                  : switch (phase) {
                      RunnerPhase.setup => _setup(context),
                      _ => _progress(context),
                    },
        ),
      );
    });
  }

  Widget _setup(BuildContext context) {
    final c = controller;
    final ws = c.ws;
    final col = c.collection!;
    final folder = ws.folder(c.folderId.value);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        DropdownButtonFormField<String>(
          initialValue: col.id,
          isExpanded: true,
          decoration: const InputDecoration(labelText: 'Collection'),
          items: [for (final x in ws.collections) DropdownMenuItem(value: x.id, child: Text(x.name, overflow: TextOverflow.ellipsis))],
          onChanged: c.setCollection,
        ),
        if (folder != null)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Wrap(crossAxisAlignment: WrapCrossAlignment.center, spacing: 8, children: [
              Text('Folder: ${ws.breadcrumbOf(col.id, folder.id)}', style: context.tt.bodyMedium),
              TextButton(onPressed: c.clearFolder, child: const Text('Whole collection')),
            ]),
          ),
        const SizedBox(height: 8),
        const Align(alignment: Alignment.centerLeft, child: EnvChip()),
        DfSectionHeader('Requests (${c.selected.length} of ${c.order.length})', action: c.selected.length == c.order.length ? 'Select none' : 'Select all', onAction: () {
          if (c.selected.length == c.order.length) {
            c.selected.clear();
          } else {
            c.selected.addAll(c.order);
          }
        }),
        if (c.order.isEmpty)
          const DfEmptyState(icon: Icons.inbox_rounded, title: 'No requests here', message: 'This collection or folder has no requests.')
        else
          DfListGroup(children: [
            for (var i = 0; i < c.order.length; i++) _requestRow(context, i, c.order[i]),
          ]),
        const SizedBox(height: 8),
        Text('Default order: sub-folder requests first, then requests directly in the folder, keeping their order. Use the arrows to reorder.', style: context.tt.bodySmall),
        const DfSectionHeader('Run settings'),
        DfCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              DfSliderField(label: 'Iterations', value: c.iterations.value, min: 1, max: 100, divisions: 99, onChanged: (v) => c.iterations.value = v),
              DfSliderField(label: 'Delay between requests', value: c.delaySeconds.value, min: 0, max: 60, divisions: 60, unit: 's', onChanged: (v) => c.delaySeconds.value = v),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Stop on first error'),
                subtitle: const Text('Otherwise the run continues and reports each failure'),
                value: c.stopOnError.value,
                onChanged: (v) => c.stopOnError.value = v,
              ),
              const Divider(),
              Text('Data file (optional)', style: context.tt.titleSmall),
              const SizedBox(height: 4),
              Text(
                c.data.value == null
                    ? 'CSV with a header row, or a JSON array of objects. Row values are available as {{column}} for one iteration each.'
                    : '${c.dataName.value}: ${c.data.value!.rows.length} rows · columns ${c.data.value!.columns.join(', ')}',
                style: context.tt.bodySmall,
              ),
              for (final w in c.data.value?.warnings ?? const <String>[]) Padding(padding: const EdgeInsets.only(top: 6), child: DfBanner(w, tone: DfTone.warning)),
              Wrap(spacing: 8, children: [
                TextButton.icon(onPressed: c.pickData, icon: const Icon(Icons.table_chart_outlined), label: const Text('Choose data file')),
                if (c.data.value != null)
                  TextButton(onPressed: () {
                    c.data.value = null;
                    c.dataName.value = null;
                  }, child: const Text('Remove')),
              ]),
            ],
          ),
        ),
        const SizedBox(height: 12),
        if (c.collectionHasScripts)
          (col.scriptsEnabled)
              ? const DfBanner('Scripts are enabled for this collection and run around each request.', tone: DfTone.info)
              : DfCard(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      const DfBanner('This collection has scripts, but they are disabled. Requests may behave differently than in Postman.', tone: DfTone.warning),
                      CheckboxListTile(
                        key: const ValueKey('api-run-no-scripts'),
                        contentPadding: EdgeInsets.zero,
                        controlAffinity: ListTileControlAffinity.leading,
                        title: const Text('Run without scripts'),
                        value: c.runWithoutScripts.value,
                        onChanged: (v) => c.runWithoutScripts.value = v ?? false,
                      ),
                    ],
                  ),
                ),
        const SizedBox(height: 8),
        Text('${c.runIds.length} × ${c.iterations.value.round()} = ${c.runIds.length * c.iterations.value.round()} sends. No concurrency; nothing is retried automatically.', style: context.tt.bodySmall),
      ],
    );
  }

  Widget _requestRow(BuildContext context, int i, String id) {
    final c = controller;
    final r = c.ws.request(id);
    if (r == null) return const SizedBox.shrink();
    final on = c.selected.contains(id);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Row(
        children: [
          Checkbox(key: ValueKey('api-run-sel-$i'), value: on, semanticLabel: 'Include ${r.name}', onChanged: (_) => c.toggle(id)),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Wrap(spacing: 6, runSpacing: 4, crossAxisAlignment: WrapCrossAlignment.center, children: [
                  MethodBadge(r.method),
                  Text(r.name, style: context.tt.titleSmall),
                  if (isNonIdempotent(r.method)) const DfStatusChip('Not idempotent', tone: DfTone.warning, icon: Icons.warning_amber_rounded),
                ]),
                Text(c.ws.breadcrumb(r), style: context.tt.bodySmall),
              ],
            ),
          ),
          IconButton(tooltip: 'Move up', icon: const Icon(Icons.arrow_upward_rounded), onPressed: i == 0 ? null : () => c.move(i, -1)),
          IconButton(tooltip: 'Move down', icon: const Icon(Icons.arrow_downward_rounded), onPressed: i == c.order.length - 1 ? null : () => c.move(i, 1)),
        ],
      ),
    );
  }

  Widget _progress(BuildContext context) {
    final c = controller;
    final s = c.summary.value;
    final total = c.totalSteps.value;
    final running = c.phase.value == RunnerPhase.running;
    final totals = s?.totals ?? c.results.fold<RunnerTotals>(const RunnerTotals(), (t, r) => t.add(r));
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        DfCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Wrap(spacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
                Text('Run report', style: context.tt.titleMedium),
                DfStatusChip(running ? 'Running' : runnerStatusLabel(s?.status ?? RunnerStatus.completed),
                    tone: running ? DfTone.info : (s?.status == RunnerStatus.completed && totals.errorRequests == 0 ? DfTone.success : DfTone.warning)),
              ]),
              const SizedBox(height: 12),
              LinearProgressIndicator(value: total == 0 ? 0 : c.done.value / total),
              const SizedBox(height: 6),
              Text('${c.done.value} of $total sent${c.current.value != null && running ? ' · now: ${c.current.value}' : ''}', style: context.tt.bodySmall),
              const SizedBox(height: 12),
              Wrap(spacing: 8, runSpacing: 8, children: [
                for (final (l, v) in [('Passed', totals.passed), ('Failed', totals.failed), ('Errors', totals.errors), ('Skipped', totals.skipped), ('Requests with errors', totals.errorRequests)])
                  SizedBox(width: 140, child: DfStatTile(label: l, value: '$v')),
              ]),
              if (s != null && s.status == RunnerStatus.cancelled)
                const Padding(padding: EdgeInsets.only(top: 12), child: DfBanner('Cancelled: remaining requests were not sent. Requests already sent may have changed server data.', tone: DfTone.warning)),
              if (!running) ...[
                const SizedBox(height: 12),
                Wrap(spacing: 8, children: [
                  OutlinedButton.icon(onPressed: () => c.export(csv: false), icon: const Icon(Icons.data_object_rounded), label: const Text('JSON report')),
                  OutlinedButton.icon(onPressed: () => c.export(csv: true), icon: const Icon(Icons.table_view_rounded), label: const Text('CSV report')),
                ]),
                const SizedBox(height: 6),
                Text('Reports are redacted: no bodies, headers or secret values.', style: context.tt.bodySmall),
              ],
            ],
          ),
        ),
        const DfSectionHeader('Requests'),
        if (c.results.isEmpty) Text('Waiting for the first response…', style: context.tt.bodySmall),
        for (final r in c.results.reversed.take(300)) RunnerResultTile(r),
      ],
    );
  }
}

class RunnerResultTile extends StatelessWidget {
  const RunnerResultTile(this.r, {super.key});
  final RunnerStepResult r;

  @override
  Widget build(BuildContext context) {
    final label = r.status != null ? '${r.status}' : (r.errorKind ?? 'Error');
    return DfCard(
      padding: const EdgeInsets.all(12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(spacing: 8, runSpacing: 4, crossAxisAlignment: WrapCrossAlignment.center, children: [
            MethodBadge(r.method),
            Text(r.name, style: context.tt.titleSmall),
            DfStatusChip(label, tone: r.isError ? DfTone.error : DfTone.success),
          ]),
          const SizedBox(height: 4),
          Text('Iteration ${r.iteration + 1} · ${r.durationMs} ms · ${r.passed} passed, ${r.failed} failed, ${r.errors} errors${r.skipped > 0 ? ', ${r.skipped} skipped' : ''}', style: context.tt.bodySmall),
          if (r.error != null) Text(r.error!, style: context.tt.bodySmall?.copyWith(color: context.df.error), maxLines: 4, overflow: TextOverflow.ellipsis),
        ],
      ),
    );
  }
}
