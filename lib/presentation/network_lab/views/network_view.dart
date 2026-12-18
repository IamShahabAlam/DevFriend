import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../../routes/app_pages.dart';
import '../../../app/service/service_handler/settings_store.dart';
import '../../../domain/platform/capability.dart';
import '../../../app/utils/custom_functions/logger.dart';
import '../../../app/config/tokens.dart';
import '../../../app/utils/custom_functions/format.dart';
import '../../../app/utils/custom_widgets/df_components.dart';
import '../../../app/utils/custom_widgets/df_io.dart';
import '../../../app/utils/custom_widgets/df_page.dart';
import '../../../domain/network_lab/bandwidth.dart';
import '../../../domain/network_lab/net_draft.dart';
import '../../../data/services/network_lab/network_lab_service.dart';
import '../../../data/services/network_lab/network_session_controller.dart';
import 'net_widgets.dart';
import 'profiles_view.dart';

/// NET-S01 controller: edits the draft; only Start/Apply changes live behaviour.
class NetworkController extends GetxController {
  final svc = NetworkLabService.to;
  final session = NetworkSessionController.to;

  final starting = false.obs;
  final startProblem = RxnString();
  final problems = <String>[].obs;

  @override
  void onInit() {
    super.onInit();
    _init();
  }

  Future<void> _init() async {
    try {
      await svc.ready();
      await Future.wait([svc.refreshSupport(), svc.startConnectivity(), session.reconcile()]);
    } catch (e) {
      Logger.logs('NetworkController init failed: $e');
    }
  }

  NetDraft get draft => svc.draft.value;

  void selectPreset(NetPreset p) {
    problems.clear();
    svc.setDraft(draft.withPreset(p));
  }

  void setMode(BandwidthMode m) => svc.setDraft(draft.copyWith(bandwidthMode: m, offline: false));
  void setDownCap(int? kbps) => svc.setDraft(draft.copyWith(downKbps: () => kbps, bandwidthMode: BandwidthMode.absolute, offline: false));
  void setDownPercent(double? p) => svc.setDraft(draft.copyWith(downPercent: () => p, bandwidthMode: BandwidthMode.percentage, offline: false));

  void reset() {
    problems.clear();
    startProblem.value = null;
    svc.resetDraft();
    DfFeedback.toast('Settings reset to Normal (nothing was started or stopped)');
  }

  List<String> _validate() => draft.validate(baseline: svc.baseline.value, nowUtc: DateTime.now().toUtc(), support: svc.support.value);

  /// Start: validate → (existing VPN warning) → consent → start. Reports honest outcomes.
  Future<void> start(BuildContext context) async {
    startProblem.value = null;
    if (svc.support.value == null) await svc.refreshSupport();
    final p = _validate();
    problems.assignAll(p);
    if (p.isNotEmpty) return;
    try {
      await svc.refreshConnection();
      if (svc.info.value?.otherVpnActive == true) {
        final go = await DfFeedback.confirm(
          'Another VPN is active',
          'Android allows one VPN at a time. Continuing asks Android for permission; if you approve, the other VPN disconnects. DevFriend never replaces it silently.',
          confirm: 'Continue',
        );
        if (!go) return;
      }
      starting.value = true;
      await svc.flushDraft();
      final outcome = await session.start(draft.toConfig(svc.baseline.value));
      switch (outcome) {
        case StartOk():
          if (context.mounted) Get.toNamed(PageNames.netSession);
        case StartConsentDenied():
          startProblem.value = 'VPN permission was not granted, so no session was started. Network simulation needs Android\'s VPN consent.';
        case StartFailed(:final message):
          startProblem.value = message;
      }
    } catch (e) {
      Logger.logs('Network start failed: $e');
      startProblem.value = 'The simulation could not start: $e';
    } finally {
      starting.value = false;
    }
  }

  /// Applies the current draft to the running session.
  Future<void> apply() async {
    final p = _validate();
    problems.assignAll(p);
    if (p.isNotEmpty) return;
    starting.value = true;
    final r = await session.apply(draft.toConfig(svc.baseline.value));
    starting.value = false;
    if (r is Err<void>) {
      startProblem.value = r.message;
    } else {
      DfFeedback.toast('Changes applied to the running session');
    }
  }

  Future<void> saveAsProfile() async {
    final name = await promptProfileName(initial: draft.profileName ?? '${draft.preset.label} network');
    if (name == null) return;
    try {
      await svc.createProfile(name, draft);
      DfFeedback.toast('Profile saved (not started)');
    } catch (e) {
      Logger.logs('Save profile failed: $e');
      DfFeedback.toast('Could not save the profile', error: true);
    }
  }
}

class NetworkBinding implements Bindings {
  @override
  void dependencies() => Get.lazyPut(NetworkController.new);
}

class NetworkView extends GetView<NetworkController> {
  const NetworkView({super.key});

  @override
  Widget build(BuildContext context) {
    final svc = controller.svc;
    final session = controller.session;
    return Obx(() {
      final active = session.isActive;
      final vpn = svc.support.value?.vpn;
      return DfPage(
        title: 'Network Lab',
        toolId: 'net.home',
        bottom: DfPrimaryBar(children: [
          if (active) ...[
            OutlinedButton(onPressed: controller.starting.value ? null : controller.apply, child: const Text('Apply changes')),
            FilledButton.icon(onPressed: () => Get.toNamed(PageNames.netSession), icon: const Icon(Icons.play_circle_outline_rounded), label: const Text('View session')),
          ] else
            FilledButton.icon(
              key: const ValueKey('net-start'),
              onPressed: controller.starting.value || vpn == null || !controlEnabled(vpn) ? null : () => controller.start(context),
              icon: controller.starting.value
                  ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                  : const Icon(Icons.play_arrow_rounded),
              label: Text(controller.starting.value ? 'Starting…' : 'Start simulation'),
            ),
        ]),
        body: !svc.loaded.value
            ? const Padding(padding: EdgeInsets.all(32), child: Center(child: CircularProgressIndicator()))
            : Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (svc.loadError.value != null) ...[DfBanner(svc.loadError.value!, tone: DfTone.warning), const SizedBox(height: 12)],
                  const _ConnectionCard(),
                  const SizedBox(height: 12),
                  const _SessionBanner(),
                  if (vpn != null && !vpn.usable) ...[
                    DfCapabilityBanner(vpn, feature: 'Network simulation'),
                    const SizedBox(height: 4),
                    Text('Speed test, network monitor and saved profiles still work.', style: context.tt.bodySmall),
                  ],
                  if (controller.startProblem.value != null) ...[
                    const SizedBox(height: 12),
                    DfBanner(controller.startProblem.value!, tone: DfTone.error, title: 'Not started', action: 'Dismiss', onAction: () => controller.startProblem.value = null),
                  ],
                  if (controller.problems.isNotEmpty) ...[
                    const SizedBox(height: 12),
                    DfBanner(controller.problems.map((p) => '• $p').join('\n'), tone: DfTone.warning, title: 'Fix before starting'),
                  ],
                  const DfSectionHeader('Connection profile'),
                  DfChoiceChips<NetPreset>(
                    values: NetPreset.values,
                    selected: svc.draft.value.preset,
                    label: (p) => p.label,
                    onSelected: controller.selectPreset,
                  ),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: TextButton.icon(onPressed: () => Get.toNamed(PageNames.netProfiles), icon: const Icon(Icons.bookmarks_outlined), label: const Text('Saved profiles')),
                  ),
                  const SizedBox(height: 4),
                  const _SpeedLimitCard(),
                  const DfSectionHeader('Apply to'),
                  DfListGroup(children: [
                    DfTile(
                      module: 'NET',
                      icon: Icons.apps_rounded,
                      title: svc.draft.value.allApps ? 'All eligible apps' : 'Selected apps',
                      subtitle: svc.draft.value.allApps
                          ? 'DevFriend excluded · impact warning applies'
                          : (svc.draft.value.packages.isEmpty ? 'No app selected yet' : _appNames(svc.draft.value)),
                      onTap: () => Get.toNamed(PageNames.netScope),
                    ),
                    DfTile(module: 'NET', icon: Icons.network_check_rounded, title: 'Network monitor', subtitle: 'Transport, switching & live counters', onTap: () => Get.toNamed(PageNames.netMonitor)),
                    DfTile(module: 'NET', icon: Icons.bookmark_add_outlined, title: 'Save as profile', subtitle: 'Saving never starts a session', onTap: controller.saveAsProfile),
                  ]),
                  const SizedBox(height: 12),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: TextButton.icon(onPressed: controller.reset, icon: const Icon(Icons.restart_alt_rounded), label: const Text('Reset to default')),
                  ),
                ],
              ),
      );
    });
  }

  static String _appNames(NetDraft d) {
    final names = [for (final p in d.packages) d.appLabels[p] ?? p];
    return names.length <= 2 ? names.join(', ') : '${names.take(2).join(', ')} +${names.length - 2}';
  }
}

class _ConnectionCard extends StatelessWidget {
  const _ConnectionCard();

  @override
  Widget build(BuildContext context) {
    final svc = NetworkLabService.to;
    return Obx(() {
      final transport = NetworkLabService.transportLabel(svc.transports);
      final r = svc.reach.value;
      final validated = svc.info.value?.fields['validated'];
      final last = svc.lastMeasurement;
      final unit = SettingsStore.to.speedUnit.value;
      final (chip, tone) = switch (r.state) {
        ReachState.noConnection => ('No connection', DfTone.error),
        ReachState.checking => ('Checking…', DfTone.info),
        ReachState.verified => ('Internet verified', DfTone.success),
        ReachState.noInternet => ('No internet detected', DfTone.error),
        ReachState.notChecked => ('Not checked', DfTone.neutral),
      };
      final reachText = switch (r.state) {
        ReachState.verified => 'Reachability check: reached ${r.host} ${r.at == null ? '' : Format.relative(r.at!)}',
        ReachState.noInternet => 'Reachability check: could not reach ${r.host} (${r.detail ?? 'unreachable'})',
        ReachState.checking => 'Checking reachability of ${r.host}…',
        ReachState.noConnection => 'No network transport is connected',
        ReachState.notChecked => svc.provider == null
            ? 'Internet reachability not checked. Set up a speed-test endpoint to check it.'
            : 'Internet reachability not checked. A connected link does not prove internet access.',
      };
      return DfCard(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(_icon(transport), color: context.df.module('NET').fg),
                const SizedBox(width: 10),
                Expanded(child: Text(transport == 'No connection' ? 'No connection' : '$transport connection', style: context.tt.titleMedium)),
              ],
            ),
            const SizedBox(height: 8),
            Semantics(label: 'Internet reachability: $chip', child: NetPill(chip, tone: tone)),
            const SizedBox(height: 6),
            Text(reachText, style: context.tt.bodySmall),
            if (validated is bool) Text('Android network validation: ${validated ? 'validated' : 'not validated'} (reported by the OS)', style: context.tt.bodySmall),
            Wrap(spacing: 8, children: [
              if (svc.provider != null)
                TextButton(onPressed: r.state == ReachState.checking ? null : svc.checkReachability, child: Text('Check ${svc.provider!.host}')),
            ]),
            const SizedBox(height: 4),
            if (last == null)
              Text('No measurement yet. Run a speed test to measure this connection.', style: context.tt.bodyMedium)
            else ...[
              Row(children: [
                Expanded(child: DfStatTile(label: 'Download', value: last.downBps == null ? '—' : Format.bitrate(last.downBps!, unit: unit).split(' ').first, unit: last.downBps == null ? null : unit)),
                const SizedBox(width: 8),
                Expanded(child: DfStatTile(label: 'Upload', value: last.upBps == null ? '—' : Format.bitrate(last.upBps!, unit: unit).split(' ').first, unit: last.upBps == null ? null : unit)),
              ]),
              const SizedBox(height: 6),
              Text(
                'Measured ${Format.relative(last.at)} (${Format.dateTime(last.at)}) via ${last.host}'
                '${last.latencyMs == null ? '' : ' · HTTPS latency ${last.latencyMs!.toStringAsFixed(0)} ms'}'
                '${last.jitterMs == null ? '' : ' · jitter ${last.jitterMs!.toStringAsFixed(0)} ms'}',
                style: context.tt.bodySmall,
              ),
            ],
            const SizedBox(height: 8),
            Align(
              alignment: Alignment.centerRight,
              child: FilledButton.tonalIcon(onPressed: () => Get.toNamed(PageNames.netSpeedTest), icon: const Icon(Icons.speed_rounded), label: const Text('Speed test')),
            ),
          ],
        ),
      );
    });
  }

  static IconData _icon(String t) => t.startsWith('Wi-Fi')
      ? Icons.wifi_rounded
      : t.startsWith('Cellular')
          ? Icons.signal_cellular_alt_rounded
          : t.startsWith('Ethernet')
              ? Icons.settings_ethernet_rounded
              : t == 'No connection'
                  ? Icons.wifi_off_rounded
                  : Icons.lan_outlined;
}

class _SessionBanner extends StatelessWidget {
  const _SessionBanner();

  @override
  Widget build(BuildContext context) {
    final s = NetworkSessionController.to;
    return Obx(() {
      if (s.isInterrupted) {
        return Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: DfBanner(s.interruptedReason.value!, tone: DfTone.error, title: 'Simulation interrupted', action: 'Details', onAction: () => Get.toNamed(PageNames.netSession)),
        );
      }
      if (!s.isActive) return const SizedBox.shrink();
      final e = s.event.value;
      return Padding(
        padding: const EdgeInsets.only(bottom: 12),
        child: DfBanner(
          '${e.config == null ? '' : sessionSummary(e.config!)}\nPresets and edits change the draft only; use Apply changes to update the running session.',
          tone: DfTone.info,
          title: 'Simulation ${e.state.name}',
          action: 'View session',
          onAction: () => Get.toNamed(PageNames.netSession),
        ),
      );
    });
  }
}

class _SpeedLimitCard extends StatelessWidget {
  const _SpeedLimitCard();

  @override
  Widget build(BuildContext context) {
    final c = Get.find<NetworkController>();
    final svc = c.svc;
    return Obx(() {
      final d = svc.draft.value;
      final base = svc.baseline.value;
      final now = DateTime.now().toUtc();
      final (down, up) = d.effectiveCaps(base);
      final shaping = svc.capability(NetFeature.shaping);
      return DfCard(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Wrap(spacing: 8, runSpacing: 4, crossAxisAlignment: WrapCrossAlignment.center, children: [
              Text('Speed limit', style: context.tt.titleMedium),
              NetPill(d.label, tone: d.offline ? DfTone.warning : DfTone.neutral),
            ]),
            const SizedBox(height: 8),
            if (d.offline)
              CapabilityGate(
                feature: NetFeature.offline,
                capability: svc.capability(NetFeature.offline),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text('All scoped traffic blocked', style: context.tt.headlineSmall?.copyWith(fontWeight: FontWeight.w700)),
                  const SizedBox(height: 4),
                  Text('Wi-Fi or mobile data stays connected; DNS and IPv4/IPv6 traffic of the selected apps is dropped. Apps may still show cached content.', style: context.tt.bodySmall),
                ]),
              )
            else ...[
              Text.rich(TextSpan(children: [
                TextSpan(text: down == null ? 'Unlimited' : (down == 0 ? 'Blocked' : Bandwidth.number(down)), style: context.tt.headlineMedium?.copyWith(fontWeight: FontWeight.w800)),
                if (down != null && down > 0) TextSpan(text: ' ${Bandwidth.unitFor(down).label} download', style: context.tt.bodyMedium),
              ])),
              const SizedBox(height: 8),
              CapabilityGate(
                feature: NetFeature.shaping,
                capability: shaping,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    SegmentedButton<BandwidthMode>(
                      segments: const [ButtonSegment(value: BandwidthMode.absolute, label: Text('Absolute')), ButtonSegment(value: BandwidthMode.percentage, label: Text('Percentage'))],
                      selected: {d.bandwidthMode},
                      onSelectionChanged: (s) => c.setMode(s.first),
                    ),
                    const SizedBox(height: 8),
                    if (d.bandwidthMode == BandwidthMode.absolute)
                      CapStepSlider(label: 'Download cap', kbps: d.downKbps, onChanged: c.setDownCap)
                    else
                      PercentSlider(label: 'Download', percent: d.downPercent, baselineKbps: base?.downKbps, onChanged: c.setDownPercent),
                    if (d.bandwidthMode == BandwidthMode.percentage)
                      Padding(
                        padding: const EdgeInsets.only(top: 4),
                        child: Text(
                          '${baselineLabel(base, now)}${base == null ? '' : ' · ${Format.relative(base.measuredAt)}'}'
                          '${base != null && !base.usable(now) ? '\nRun a fresh speed test, or accept this baseline as Manual in Advanced settings.' : ''}',
                          style: context.tt.bodySmall,
                        ),
                      ),
                  ],
                ),
              ),
            ],
            const SizedBox(height: 12),
            Row(children: [
              Expanded(child: DfStatTile(label: 'Upload cap', value: Bandwidth.label(up), onTap: () => Get.toNamed(PageNames.netAdvanced))),
              const SizedBox(width: 8),
              Expanded(child: DfStatTile(label: 'Added latency', value: '${d.offline ? 0 : d.latencyMs}', unit: 'ms', caption: 'one-way, not RTT', onTap: () => Get.toNamed(PageNames.netAdvanced))),
            ]),
            const SizedBox(height: 12),
            OutlinedButton.icon(onPressed: () => Get.toNamed(PageNames.netAdvanced), icon: const Icon(Icons.tune_rounded), label: const Text('Advanced settings')),
            const SizedBox(height: 6),
            Text(d.advancedSummary(base), style: context.tt.bodySmall),
          ],
        ),
      );
    });
  }
}

/// 0-100% of baseline slider; "Not limited" is a separate state from 0% (= block).
class PercentSlider extends StatelessWidget {
  const PercentSlider({super.key, required this.label, required this.percent, required this.baselineKbps, required this.onChanged});
  final String label;
  final double? percent;
  final int? baselineKbps;
  final ValueChanged<double?> onChanged;

  @override
  Widget build(BuildContext context) {
    final p = percent;
    final cap = p == null || baselineKbps == null ? null : Bandwidth.capFromPercent(baselineKbps!, p);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(alignment: WrapAlignment.spaceBetween, crossAxisAlignment: WrapCrossAlignment.center, children: [
          Text('$label: ${p == null ? 'not limited' : '${p.round()}% of baseline remains'}', style: context.tt.titleSmall),
          MergeSemantics(
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              Flexible(child: Text('Limit', style: context.tt.bodySmall)),
              Switch(value: p != null, onChanged: (v) => onChanged(v ? 50 : null)),
            ]),
          ),
        ]),
        if (p != null) ...[
          Slider(
            value: p.clamp(0, 100),
            min: 0,
            max: 100,
            divisions: 100,
            label: '${p.round()}%',
            semanticFormatterCallback: (v) => '${v.round()} percent of baseline',
            onChanged: (v) => onChanged(v.roundToDouble()),
          ),
          Text(
            cap == null ? 'Computed cap: needs a baseline' : 'Computed cap: ${Bandwidth.label(cap)} (${p.round()}% of ${Bandwidth.label(baselineKbps)})',
            style: context.tt.bodySmall?.copyWith(fontWeight: FontWeight.w600),
          ),
        ],
      ],
    );
  }
}
