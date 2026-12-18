import 'dart:async';

import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../../routes/app_pages.dart';
import '../../../domain/platform/capability.dart';
import '../../../domain/platform/contracts/network_engine.dart';
import '../../../app/utils/custom_functions/logger.dart';
import '../../../app/config/tokens.dart';
import '../../../app/utils/custom_functions/format.dart';
import '../../../app/utils/custom_widgets/df_components.dart';
import '../../../app/utils/custom_widgets/df_io.dart';
import '../../../app/utils/custom_widgets/df_page.dart';
import '../../../domain/network_lab/bandwidth.dart';
import 'net_widgets.dart';
import '../../../data/services/network_lab/network_lab_service.dart';
import '../../../data/services/network_lab/network_session_controller.dart';

class SessionScreenController extends GetxController {
  final session = NetworkSessionController.to;
  final svc = NetworkLabService.to;
  final now = DateTime.now().obs;
  final busy = false.obs;
  final problem = RxnString();
  Timer? _tick;

  @override
  void onInit() {
    super.onInit();
    _tick = Timer.periodic(const Duration(seconds: 1), (_) => now.value = DateTime.now());
    _reconcile();
  }

  Future<void> _reconcile() async {
    try {
      await svc.ready();
      await session.reconcile();
    } catch (e) {
      Logger.logs('Session reconcile failed: $e');
    }
  }

  @override
  void onClose() {
    _tick?.cancel();
    super.onClose();
  }

  Future<void> stop() async {
    busy.value = true;
    try {
      await session.stop();
      DfFeedback.toast(session.isActive ? 'Stop requested; the engine is still stopping' : 'Simulation stopped');
    } catch (e) {
      Logger.logs('Network session stop failed: $e');
      problem.value = 'Stop reported an error: $e. Open Active Sessions and use Stop all to retry.';
    } finally {
      busy.value = false;
    }
  }

  Future<void> applyDraft() async {
    final d = svc.draft.value;
    final issues = d.validate(baseline: svc.baseline.value, nowUtc: DateTime.now().toUtc(), support: svc.support.value);
    if (issues.isNotEmpty) {
      problem.value = issues.join('\n');
      return;
    }
    busy.value = true;
    final r = await session.apply(d.toConfig(svc.baseline.value));
    busy.value = false;
    if (r is Err<void>) {
      problem.value = r.message;
    } else {
      problem.value = null;
      DfFeedback.toast('Changes applied');
    }
  }
}

class SessionScreenBinding implements Bindings {
  @override
  void dependencies() => Get.lazyPut(SessionScreenController.new);
}

/// NET-S06 Running network session: configured targets vs observed values, phase countdown, Apply/Stop.
class SessionView extends GetView<SessionScreenController> {
  const SessionView({super.key});

  @override
  Widget build(BuildContext context) {
    final s = controller.session;
    return Obx(() {
      final e = s.event.value;
      final active = s.isActive;
      final interrupted = s.isInterrupted;
      return DfPage(
        title: 'Network session',
        subtitle: 'Network Lab · live status',
        bottom: active || interrupted
            ? DfPrimaryBar(children: [
                FilledButton.icon(
                  key: const ValueKey('net-stop'),
                  style: FilledButton.styleFrom(backgroundColor: context.df.error, foregroundColor: context.cs.onError),
                  onPressed: controller.busy.value ? null : controller.stop,
                  icon: const Icon(Icons.stop_circle_outlined),
                  label: Text(interrupted && !active ? 'Clean up' : 'Stop simulation'),
                ),
              ])
            : null,
        body: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (interrupted) ...[
              DfCapabilityBanner(Capability(CapabilityStatus.interrupted, reason: s.interruptedReason.value), feature: 'Network simulation'),
              const SizedBox(height: 12),
            ],
            if (controller.problem.value != null) ...[
              DfBanner(controller.problem.value!, tone: DfTone.error, action: 'Dismiss', onAction: () => controller.problem.value = null),
              const SizedBox(height: 12),
            ],
            if (!active && !interrupted)
              DfEmptyState(
                icon: Icons.play_circle_outline_rounded,
                title: 'No simulation running',
                message: 'The network engine reports no active session. Opening this screen never starts one.',
                action: 'Open Network Lab',
                onAction: () => Get.previousRoute == PageNames.network ? Get.back<void>() : Get.offNamed<void>(PageNames.network),
              )
            else ...[
              _Hero(e: e, now: controller.now.value, interrupted: interrupted && !active),
              if (e.config != null) ...[const SizedBox(height: 12), _Configured(c: e.config!)],
              const SizedBox(height: 12),
              _Observed(e: e, lastAt: s.lastEventAt.value, now: controller.now.value),
              if (active) ...[
                const SizedBox(height: 12),
                DfCard(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Text('Live configuration', style: context.tt.titleMedium),
                      const SizedBox(height: 4),
                      Text('Draft: ${controller.svc.draft.value.label} · ${controller.svc.draft.value.advancedSummary(controller.svc.baseline.value)}', style: context.tt.bodySmall),
                      const SizedBox(height: 8),
                      Wrap(spacing: 8, runSpacing: 8, children: [
                        OutlinedButton.icon(onPressed: () => Get.toNamed(PageNames.netAdvanced), icon: const Icon(Icons.tune_rounded), label: const Text('Edit draft')),
                        FilledButton.tonal(onPressed: controller.busy.value ? null : controller.applyDraft, child: const Text('Apply changes')),
                      ]),
                      const SizedBox(height: 6),
                      Text('If the engine cannot update atomically it restarts the VPN interface; status above reflects what it reports.', style: context.tt.bodySmall),
                    ],
                  ),
                ),
              ],
              const SizedBox(height: 12),
              const DfBanner(
                'Wi-Fi or mobile data stays connected. Only the scoped apps\' traffic goes through the local VPN; DevFriend is excluded. Leaving this screen does not stop the session.',
                tone: DfTone.info,
              ),
            ],
          ],
        ),
      );
    });
  }
}

class _Hero extends StatelessWidget {
  const _Hero({required this.e, required this.now, required this.interrupted});
  final NetworkSessionEvent e;
  final DateTime now;
  final bool interrupted;

  @override
  Widget build(BuildContext context) {
    final started = e.startedAtMs == null ? null : DateTime.fromMillisecondsSinceEpoch(e.startedAtMs!);
    final elapsed = started == null ? null : now.difference(started);
    final (label, tone) = interrupted
        ? ('Interrupted', DfTone.error)
        : switch (e.state) {
            NetworkEngineState.running => ('Running', DfTone.info),
            NetworkEngineState.starting => ('Starting', DfTone.warning),
            NetworkEngineState.paused => ('Paused', DfTone.warning),
            NetworkEngineState.stopping => ('Stopping', DfTone.warning),
            _ => (e.state.name, DfTone.neutral),
          };
    final c = e.config;
    final cycle = c?.intermittent;
    return DfCard(
      color: context.df.module('NET').bg,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(spacing: 8, runSpacing: 4, crossAxisAlignment: WrapCrossAlignment.center, children: [
            Text('NETWORK SIMULATION', style: context.tt.labelSmall?.copyWith(letterSpacing: 1)),
            NetPill(label, tone: tone),
          ]),
          const SizedBox(height: 8),
          Text(c == null ? 'Configuration not reported' : '${c.label} network', style: context.tt.headlineSmall?.copyWith(fontWeight: FontWeight.w700)),
          if (c != null) Text(c.allApps ? 'All eligible apps (DevFriend excluded)' : '${c.packages.length} selected app(s)', style: context.tt.bodyMedium),
          const SizedBox(height: 8),
          Row(children: [
            const Icon(Icons.schedule_rounded, size: 16),
            const SizedBox(width: 6),
            Flexible(child: Text(elapsed == null ? 'Start time not reported' : '${_hms(elapsed)} elapsed', style: context.tt.bodySmall)),
          ]),
          if (c?.mode == NetworkMode.intermittent) ...[
            const SizedBox(height: 10),
            Semantics(
              liveRegion: true,
              child: Text(
                e.phase == null
                    ? 'Phase not reported yet'
                    : '${e.phase == 'blocked' ? 'Blocked' : 'Connected'} phase'
                        '${e.phaseRemainingSec == null ? '' : ' · ${e.phaseRemainingSec} s left'}'
                        '${e.cycle == null ? '' : ' · cycle ${e.cycle}${cycle?.repeat == null ? '' : ' of ${cycle!.repeat}'}'}',
                style: context.tt.titleSmall?.copyWith(fontWeight: FontWeight.w700),
              ),
            ),
            if (cycle != null) Text('${cycle.connectedSeconds} s connected / ${cycle.blockedSeconds} s blocked', style: context.tt.bodySmall),
          ],
        ],
      ),
    );
  }

  static String _hms(Duration d) {
    final x = d.isNegative ? Duration.zero : d;
    return '${x.inHours.toString().padLeft(2, '0')}:${(x.inMinutes % 60).toString().padLeft(2, '0')}:${(x.inSeconds % 60).toString().padLeft(2, '0')}';
  }
}

class _Configured extends StatelessWidget {
  const _Configured({required this.c});
  final NetworkSimConfig c;

  @override
  Widget build(BuildContext context) {
    final offline = c.mode == NetworkMode.offline;
    return DfCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text('Configured targets', style: context.tt.titleMedium),
          Text('What the engine was asked to apply', style: context.tt.bodySmall),
          const SizedBox(height: 8),
          if (offline)
            Text('Offline: all scoped traffic blocked', style: context.tt.titleSmall)
          else
            _grid([
              DfStatTile(label: 'Download cap', value: Bandwidth.label(c.downKbps)),
              DfStatTile(label: 'Upload cap', value: Bandwidth.label(c.upKbps)),
              DfStatTile(label: 'Added latency', value: '${c.latencyMs}', unit: 'ms'),
              DfStatTile(label: 'Jitter', value: '${c.jitterMs}', unit: 'ms'),
              DfStatTile(label: 'Packet loss', value: Bandwidth.trim(c.lossPercent, maxDecimals: 1), unit: '%'),
              DfStatTile(label: 'Block rules', value: '${c.blockedDomains.length + c.blockedCidrs.length}', caption: c.dnsFailure == DnsFailureMode.none ? 'DNS normal' : 'DNS ${c.dnsFailure.name}'),
            ]),
        ],
      ),
    );
  }
}

class _Observed extends StatelessWidget {
  const _Observed({required this.e, required this.lastAt, required this.now});
  final NetworkSessionEvent e;
  final DateTime? lastAt;
  final DateTime now;

  @override
  Widget build(BuildContext context) {
    String rate(double? kbps) => kbps == null ? '—' : Bandwidth.trim(kbps >= 1000 ? kbps / 1000 : kbps, maxDecimals: 2);
    String? unit(double? kbps) => kbps == null ? null : (kbps >= 1000 ? 'Mbps' : 'Kbps');
    return DfCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text('Observed', style: context.tt.titleMedium),
          Text(
            'Measured by the engine across all scoped traffic${lastAt == null ? '' : ' · updated ${now.difference(lastAt!).inSeconds.clamp(0, 1 << 30)} s ago'}',
            style: context.tt.bodySmall,
          ),
          const SizedBox(height: 8),
          _grid([
            DfStatTile(label: 'Observed down', value: rate(e.observedDownKbps), unit: unit(e.observedDownKbps), caption: e.observedDownKbps == null ? 'Not reported' : null),
            DfStatTile(label: 'Observed up', value: rate(e.observedUpKbps), unit: unit(e.observedUpKbps), caption: e.observedUpKbps == null ? 'Not reported' : null),
            DfStatTile(label: 'Received', value: Format.bytes(e.bytesDown)),
            DfStatTile(label: 'Sent', value: Format.bytes(e.bytesUp)),
            DfStatTile(label: 'Packets dropped', value: '${e.packetsDropped}', caption: 'by loss, blocking or phases'),
          ]),
          const SizedBox(height: 6),
          Text('Observed rates depend on how much the apps actually send; they are not the configured caps.', style: context.tt.bodySmall),
        ],
      ),
    );
  }
}

Widget _grid(List<Widget> tiles) => LayoutBuilder(
      builder: (context, c) {
        final cols = c.maxWidth < 300 ? 1 : 2;
        final w = (c.maxWidth - (cols - 1) * DfTokens.s8) / cols;
        return Wrap(spacing: DfTokens.s8, runSpacing: DfTokens.s8, children: [for (final t in tiles) SizedBox(width: w, child: t)]);
      },
    );
