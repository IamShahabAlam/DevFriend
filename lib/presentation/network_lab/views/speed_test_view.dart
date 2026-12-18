import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../../app/service/service_handler/settings_store.dart';
import '../../../app/utils/custom_functions/logger.dart';
import '../../../app/config/tokens.dart';
import '../../../app/utils/custom_functions/format.dart';
import '../../../app/utils/custom_widgets/df_components.dart';
import '../../../app/utils/custom_widgets/df_io.dart';
import '../../../app/utils/custom_widgets/df_page.dart';
import '../../../data/repositories/network_lab/net_repositories.dart';
import '../../../domain/network_lab/bandwidth.dart';
import '../../../domain/network_lab/speed_endpoints.dart';
import '../../../domain/network_lab/speed_math.dart';
import 'net_widgets.dart';
import '../../../data/services/network_lab/network_lab_service.dart';
import '../../../data/services/network_lab/network_session_controller.dart';
import '../../../data/services/network_lab/speed_test_runner.dart';

enum SpeedRunState { idle, running, done, failed }

class SpeedTestController extends GetxController {
  final svc = NetworkLabService.to;
  final state = SpeedRunState.idle.obs;
  final progress = Rxn<SpeedProgress>();
  final result = Rxn<SpeedTestResult>();
  final failure = RxnString();
  final editingEndpoint = false.obs;
  final customDown = TextEditingController();
  final customUp = TextEditingController();
  final downError = RxnString();
  final upError = RxnString();
  final maxSeconds = 10.obs;
  final maxMb = 25.obs;
  SpeedTestCancel? _cancel;

  /// Factory for the runner (tests may substitute limits/dio through this).
  SpeedTestRunner Function(SpeedTestLimits) runnerFactory = (l) => SpeedTestRunner(limits: l);

  @override
  void onInit() {
    super.onInit();
    customDown.text = SettingsStore.to.speedTestDownloadUrl.value;
    customUp.text = SettingsStore.to.speedTestUploadUrl.value;
    _loadPrefs();
    svc.startConnectivity();
  }

  Future<void> _loadPrefs() async {
    try {
      await svc.ready();
      maxSeconds.value = svc.prefs.maxSeconds;
      maxMb.value = svc.prefs.maxMb;
    } catch (e) {
      Logger.logs('Speed test prefs failed: $e');
    }
  }

  @override
  void onClose() {
    _cancel?.cancel(); // leaving the screen cancels a running test (it is not a background session)
    customDown.dispose();
    customUp.dispose();
    super.onClose();
  }

  SpeedTestLimits get limits => SpeedTestLimits(maxDuration: Duration(seconds: maxSeconds.value), maxBytes: maxMb.value * 1000 * 1000);

  bool get needsSetup => !svc.endpointsConfigured || editingEndpoint.value;

  Future<void> useCloudflare() async {
    await svc.saveEndpoints(SpeedTestProvider.cloudflareDownload, SpeedTestProvider.cloudflareUpload);
    customDown.text = SpeedTestProvider.cloudflareDownload;
    customUp.text = SpeedTestProvider.cloudflareUpload;
    editingEndpoint.value = false;
    DfFeedback.toast('Cloudflare speed test selected. Nothing is sent until you run a test.');
  }

  Future<void> saveCustom() async {
    downError.value = SpeedTestProvider.validate(customDown.text, download: true);
    upError.value = customUp.text.trim().isEmpty ? null : SpeedTestProvider.validate(customUp.text, download: false);
    if (downError.value != null || upError.value != null) return;
    await svc.saveEndpoints(customDown.text, customUp.text);
    editingEndpoint.value = false;
    DfFeedback.toast('Custom endpoints saved. Nothing is sent until you run a test.');
  }

  Future<void> saveLimits(int seconds, int mb) async {
    maxSeconds.value = seconds;
    maxMb.value = mb;
    try {
      await svc.prefs.saveLimits(seconds: seconds, mb: mb);
    } catch (e) {
      Logger.logs('Saving speed test limits failed: $e');
    }
  }

  Future<void> run() async {
    final p = svc.provider;
    if (p == null) {
      editingEndpoint.value = true;
      return;
    }
    failure.value = null;
    result.value = null;
    progress.value = null;
    await svc.refreshConnection();
    if (!svc.hasConnection && svc.transports.isNotEmpty) {
      state.value = SpeedRunState.failed;
      failure.value = 'You are offline: no Wi-Fi, cellular or Ethernet connection is active. Connect and try again.';
      return;
    }
    state.value = SpeedRunState.running;
    final cancel = _cancel = SpeedTestCancel();
    try {
      final r = await runnerFactory(limits).run(p, cancel: cancel, onProgress: (e) => progress.value = e);
      result.value = r;
      state.value = SpeedRunState.done;
      svc.markVerified(r.host);
      await svc.addHistory(SpeedRecord(
        id: '',
        at: r.startedAt,
        provider: r.providerName,
        host: r.host,
        downBps: r.download.bps,
        upBps: r.upload.bps,
        latencyMs: r.latencyMs,
        jitterMs: r.jitterMs,
        downBytes: r.download.bytes,
        upBytes: r.upload.bytes,
        downCapped: r.download.cap?.name,
        upCapped: r.upload.cap?.name,
        simulationActive: NetworkSessionController.to.isActive,
        latencySamples: r.latencySamplesMs.length,
      ));
    } on SpeedTestFailure catch (f) {
      state.value = f.cancelled ? SpeedRunState.idle : SpeedRunState.failed;
      failure.value = f.cancelled ? null : f.message;
      if (f.cancelled) DfFeedback.toast('Speed test cancelled');
      if (f.code == 'unreachable' || f.code == 'timeout') svc.reach.value = Reachability(ReachState.noInternet, host: p.host, at: DateTime.now().toUtc(), detail: 'speed test failed');
    } catch (e) {
      Logger.logs('Speed test failed: $e');
      state.value = SpeedRunState.failed;
      failure.value = 'The speed test failed: $e';
    } finally {
      _cancel = null;
    }
  }

  void cancel() => _cancel?.cancel();

  Future<void> useAsBaseline(SpeedRecord r) async {
    if (r.downBps == null && r.upBps == null) return;
    await svc.setBaseline(SpeedBaseline(
      downKbps: r.downBps == null ? null : SpeedMath.bpsToKbps(r.downBps!),
      upKbps: r.upBps == null ? null : SpeedMath.bpsToKbps(r.upBps!),
      measuredAt: r.at,
      source: r.host,
    ));
    DfFeedback.toast('Saved as the percentage baseline');
  }

  Future<void> clearHistory() async {
    if (await DfFeedback.confirm('Clear speed-test history?', 'Deletes all saved results on this device. The baseline is kept.', confirm: 'Clear', destructive: true)) {
      await svc.clearHistory();
    }
  }
}

class SpeedTestBinding implements Bindings {
  @override
  void dependencies() => Get.lazyPut(SpeedTestController.new);
}

/// NET-S02 Speed test: disclosed endpoint, data use, progress/Cancel, actual results and history.
class SpeedTestView extends GetView<SpeedTestController> {
  const SpeedTestView({super.key});

  @override
  Widget build(BuildContext context) {
    final svc = controller.svc;
    return Obx(() {
      final running = controller.state.value == SpeedRunState.running;
      final setup = controller.needsSetup;
      return PopScope(
        canPop: true,
        onPopInvokedWithResult: (didPop, _) {
          if (didPop) controller.cancel();
        },
        child: DfPage(
          title: 'Speed test',
          toolId: 'net.speedtest',
          bottom: setup
              ? null
              : DfPrimaryBar(children: [
                  running
                      ? OutlinedButton.icon(key: const ValueKey('speed-cancel'), onPressed: controller.cancel, icon: const Icon(Icons.close_rounded), label: const Text('Cancel test'))
                      : FilledButton.icon(
                          key: const ValueKey('speed-run'),
                          onPressed: controller.run,
                          icon: const Icon(Icons.speed_rounded),
                          label: Text(controller.state.value == SpeedRunState.idle ? 'Run speed test' : 'Test again'),
                        ),
                ]),
          body: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (setup) const _SetupCard() else const _EndpointCard(),
              const SizedBox(height: 12),
              if (!setup) ...[
                if (controller.failure.value != null) ...[
                  DfBanner(controller.failure.value!, tone: DfTone.error, title: 'Test failed', action: 'Try again', onAction: controller.run),
                  const SizedBox(height: 12),
                ],
                if (running) const _ProgressCard(),
                if (controller.result.value != null && !running) _ResultCard(r: controller.result.value!),
                const SizedBox(height: 12),
                const DfBanner(
                  'DevFriend is excluded from its own network simulation, so this measures your normal connection (a baseline), even while a simulation runs for other apps.',
                  tone: DfTone.info,
                ),
                DfSectionHeader('History', action: svc.history.isEmpty ? null : 'Clear', onAction: controller.clearHistory),
                if (svc.history.isEmpty)
                  const DfEmptyState(icon: Icons.history_rounded, title: 'No tests yet', message: 'Results are saved here (newest 100, metadata only).')
                else
                  DfListGroup(children: [for (final r in svc.history.take(30)) _HistoryTile(r: r)]),
              ],
            ],
          ),
        ),
      );
    });
  }
}

class _SetupCard extends StatelessWidget {
  const _SetupCard();

  @override
  Widget build(BuildContext context) {
    final c = Get.find<SpeedTestController>();
    final est = Format.bytes(c.limits.estimatedMaxBytes(upload: true));
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        DfCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text('Choose a speed-test endpoint', style: context.tt.titleMedium),
              const SizedBox(height: 6),
              Text('DevFriend has no built-in test server and never contacts one until you choose it and press Run.', style: context.tt.bodyMedium),
            ],
          ),
        ),
        const SizedBox(height: 12),
        DfCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text('Use Cloudflare speed test (speed.cloudflare.com)', style: context.tt.titleSmall),
              const SizedBox(height: 6),
              Text(
                'An external third-party service operated by Cloudflare. Test requests reveal your IP address to Cloudflare and are subject to its terms and privacy policy. '
                'Each run uses up to about $est of data (download and upload each stop at ${c.maxMb.value} MB or ${c.maxSeconds.value} s), less on slower connections.',
                style: context.tt.bodySmall,
              ),
              const SizedBox(height: 4),
              Text('Download: ${SpeedTestProvider.cloudflareDownload}\nUpload: ${SpeedTestProvider.cloudflareUpload}', style: context.tt.bodySmall),
              const SizedBox(height: 8),
              FilledButton(key: const ValueKey('use-cloudflare'), onPressed: c.useCloudflare, child: const Text('Use Cloudflare')),
            ],
          ),
        ),
        const SizedBox(height: 12),
        DfCard(
          child: Obx(() => Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text('Use custom endpoints', style: context.tt.titleSmall),
                  const SizedBox(height: 6),
                  Text('Download URL: put {bytes} where the payload size goes, or point at a static test file. Upload URL (optional) must accept a POSTed binary body. HTTPS required (plain HTTP only for local/private test servers).', style: context.tt.bodySmall),
                  const SizedBox(height: 8),
                  TextField(
                    key: const ValueKey('custom-down'),
                    controller: c.customDown,
                    keyboardType: TextInputType.url,
                    decoration: InputDecoration(labelText: 'Download URL', hintText: 'https://test.example.com/down?bytes={bytes}', errorText: c.downError.value, errorMaxLines: 3),
                  ),
                  const SizedBox(height: 8),
                  TextField(
                    key: const ValueKey('custom-up'),
                    controller: c.customUp,
                    keyboardType: TextInputType.url,
                    decoration: InputDecoration(labelText: 'Upload URL (optional)', hintText: 'https://test.example.com/up', errorText: c.upError.value, errorMaxLines: 3),
                  ),
                  const SizedBox(height: 8),
                  Wrap(spacing: 8, children: [
                    OutlinedButton(onPressed: c.saveCustom, child: const Text('Save custom endpoints')),
                    if (c.svc.endpointsConfigured) TextButton(onPressed: () => c.editingEndpoint.value = false, child: const Text('Cancel')),
                  ]),
                ],
              )),
        ),
      ],
    );
  }
}

class _EndpointCard extends StatelessWidget {
  const _EndpointCard();

  @override
  Widget build(BuildContext context) {
    final c = Get.find<SpeedTestController>();
    return Obx(() {
      final p = c.svc.provider;
      final upload = p?.uploadUri != null;
      final est = Format.bytes(c.limits.estimatedMaxBytes(upload: upload));
      return DfCard(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(children: [
              Expanded(child: Text(p?.name ?? 'Endpoint not valid', style: context.tt.titleSmall)),
              if (p != null) NetPill(p.isLocal ? 'Local server' : 'External service', tone: p.isLocal ? DfTone.neutral : DfTone.warning),
            ]),
            const SizedBox(height: 4),
            if (p == null)
              Text('The saved download URL is missing or invalid. Choose an endpoint.', style: context.tt.bodySmall)
            else
              Text(
                'Data use: up to about $est per run. Each direction stops at ${c.maxSeconds.value} s or ${c.maxMb.value} MB, whichever comes first.'
                '${upload ? '' : '\nUpload is not configured and will be skipped.'}',
                style: context.tt.bodySmall,
              ),
            Wrap(spacing: 8, children: [
              TextButton(onPressed: c.state.value == SpeedRunState.running ? null : () => c.editingEndpoint.value = true, child: const Text('Change endpoint')),
              TextButton(onPressed: c.state.value == SpeedRunState.running ? null : () => _limitsSheet(context, c), child: const Text('Limits')),
            ]),
          ],
        ),
      );
    });
  }

  void _limitsSheet(BuildContext context, SpeedTestController c) {
    final secs = c.maxSeconds.value.toDouble().obs;
    final mb = c.maxMb.value.toDouble().obs;
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (sc) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Text('Per-direction limits', style: Theme.of(sc).textTheme.titleMedium),
            Obx(() => DfSliderField(label: 'Maximum time', value: secs.value, min: 3, max: 30, unit: 's', onChanged: (v) => secs.value = v)),
            Obx(() => DfSliderField(label: 'Maximum data', value: mb.value, min: 1, max: 100, unit: 'MB', onChanged: (v) => mb.value = v)),
            FilledButton(
              onPressed: () {
                c.saveLimits(secs.value.round(), mb.value.round());
                Navigator.pop(sc);
              },
              child: const Text('Save limits'),
            ),
          ]),
        ),
      ),
    );
  }
}

class _ProgressCard extends StatelessWidget {
  const _ProgressCard();

  @override
  Widget build(BuildContext context) {
    final c = Get.find<SpeedTestController>();
    final unit = SettingsStore.to.speedUnit.value;
    return Obx(() {
      final p = c.progress.value;
      final phase = switch (p?.phase) {
        SpeedPhase.download => 'Measuring download',
        SpeedPhase.upload => 'Measuring upload',
        _ => 'Measuring HTTPS latency',
      };
      final pct = ((p?.fraction ?? 0) * 100).round();
      return DfCard(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text('$phase… $pct%', style: context.tt.titleSmall),
            const SizedBox(height: 8),
            Semantics(label: '$phase progress', value: '$pct percent', child: LinearProgressIndicator(value: p?.fraction)),
            const SizedBox(height: 8),
            if (p != null && p.phase != SpeedPhase.latency)
              Text(
                '${Format.bytes(p.bytes)} transferred in ${(p.elapsed.inMilliseconds / 1000).toStringAsFixed(1)} s'
                '${p.currentBps == null ? '' : ' · ${Format.bitrate(p.currentBps!, unit: unit)} so far'}',
                style: context.tt.bodySmall,
              ),
          ],
        ),
      );
    });
  }
}

String _capLabel(DirectionResult d, SpeedTestLimits l) => switch (d.cap) {
      CapReason.time => 'Capped: stopped at the ${l.maxDuration.inSeconds} s limit',
      CapReason.bytes => 'Capped: limited to ${Format.bytes(l.maxBytes)}',
      null => 'Complete payload',
    };

class _ResultCard extends StatelessWidget {
  const _ResultCard({required this.r});
  final SpeedTestResult r;

  @override
  Widget build(BuildContext context) {
    final c = Get.find<SpeedTestController>();
    final unit = SettingsStore.to.speedUnit.value;
    String rate(double? bps) => bps == null ? '—' : Format.bitrate(bps, unit: unit).split(' ').first;
    String dirCaption(DirectionResult d) => d.skippedReason ??
        '${Format.bytes(d.bytes)} in ${(d.elapsed.inMilliseconds / 1000).toStringAsFixed(1)} s · ${_capLabel(d, c.limits)}'
            '${d.throughput?.warmupExcluded == true ? ' · warm-up excluded' : ''}';
    final record = c.svc.lastMeasurement;
    return DfCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(children: [
            Expanded(child: Text('Result', style: context.tt.titleMedium)),
            const NetPill('Completed', tone: DfTone.success),
          ]),
          Text('${r.providerName} · ${Format.dateTime(r.startedAt)} · ${Format.bytes(r.totalBytes)} used', style: context.tt.bodySmall),
          const SizedBox(height: 8),
          LayoutBuilder(builder: (context, cons) {
            final w = cons.maxWidth < 300 ? cons.maxWidth : (cons.maxWidth - DfTokens.s8) / 2;
            return Wrap(spacing: DfTokens.s8, runSpacing: DfTokens.s8, children: [
              SizedBox(width: w, child: DfStatTile(label: 'Download', value: rate(r.download.bps), unit: r.download.bps == null ? null : unit, caption: dirCaption(r.download))),
              SizedBox(width: w, child: DfStatTile(label: 'Upload', value: rate(r.upload.bps), unit: r.upload.bps == null ? null : unit, caption: dirCaption(r.upload))),
              SizedBox(width: w, child: DfStatTile(label: 'HTTPS latency', value: r.latencyMs?.toStringAsFixed(0) ?? '—', unit: 'ms', caption: 'median of ${r.latencySamplesMs.length} requests')),
              SizedBox(width: w, child: DfStatTile(label: 'Jitter', value: r.jitterMs?.toStringAsFixed(1) ?? '—', unit: 'ms', caption: 'mean |difference| of consecutive samples')),
            ]);
          }),
          const SizedBox(height: 8),
          Text(
            'HTTPS latency is the time to response headers of small HTTPS requests to ${r.host}, after one connection-setup request is discarded. It is not an ICMP ping. '
            'Jitter is the mean absolute difference between consecutive latency samples. Throughput is payload bytes over a monotonic clock.',
            style: context.tt.bodySmall,
          ),
          if (record != null && (record.downBps != null || record.upBps != null)) ...[
            const SizedBox(height: 8),
            Align(
              alignment: Alignment.centerLeft,
              child: OutlinedButton.icon(onPressed: () => c.useAsBaseline(record), icon: const Icon(Icons.flag_outlined), label: const Text('Use as percentage baseline')),
            ),
          ],
        ],
      ),
    );
  }
}

class _HistoryTile extends StatelessWidget {
  const _HistoryTile({required this.r});
  final SpeedRecord r;

  @override
  Widget build(BuildContext context) {
    final c = Get.find<SpeedTestController>();
    final unit = SettingsStore.to.speedUnit.value;
    String rate(double? bps) => bps == null ? '—' : Format.bitrate(bps, unit: unit);
    final capped = r.downCapped != null || r.upCapped != null;
    return DfTile(
      module: 'NET',
      icon: Icons.speed_rounded,
      title: '↓ ${rate(r.downBps)} · ↑ ${rate(r.upBps)}',
      subtitle: '${Format.dateTime(r.at)} · ${r.host}'
          '${r.latencyMs == null ? '' : ' · ${r.latencyMs!.toStringAsFixed(0)} ms'}'
          '${capped ? ' · capped' : ''}${r.simulationActive ? ' · simulation was running (DevFriend not shaped)' : ''}',
      trailing: PopupMenuButton<String>(
        tooltip: 'Result actions',
        onSelected: (v) {
          if (v == 'baseline') c.useAsBaseline(r);
          if (v == 'delete') c.svc.deleteHistory(r.id);
        },
        itemBuilder: (_) => const [
          PopupMenuItem(value: 'baseline', child: Text('Use as baseline')),
          PopupMenuItem(value: 'delete', child: Text('Delete')),
        ],
      ),
    );
  }
}

