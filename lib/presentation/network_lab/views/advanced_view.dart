import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../../routes/app_pages.dart';
import '../../../domain/platform/contracts/network_engine.dart';
import '../../../app/utils/custom_functions/logger.dart';
import '../../../app/config/tokens.dart';
import '../../../app/utils/custom_functions/format.dart';
import '../../../app/utils/custom_widgets/df_components.dart';
import '../../../app/utils/custom_widgets/df_io.dart';
import '../../../app/utils/custom_widgets/df_local.dart';
import '../../../app/utils/custom_widgets/df_page.dart';
import '../../../domain/network_lab/bandwidth.dart';
import '../../../domain/network_lab/net_draft.dart';
import '../../../data/services/network_lab/network_lab_service.dart';
import 'net_widgets.dart';
import 'network_view.dart' show PercentSlider;

class AdvancedController extends GetxController {
  final svc = NetworkLabService.to;
  late final TextEditingController rules = TextEditingController(text: svc.draft.value.rulesText);

  @override
  void onInit() {
    super.onInit();
    svc.ready().then((_) {
      if (rules.text != svc.draft.value.rulesText) rules.text = svc.draft.value.rulesText;
      if (svc.support.value == null) svc.refreshSupport();
    });
  }

  @override
  void onClose() {
    rules.dispose();
    super.onClose();
  }

  NetDraft get d => svc.draft.value;
  void edit(NetDraft n) => svc.setDraft(n);

  void setRules(String text) => edit(d.copyWith(rulesText: text, keepPreset: true));

  void reset() {
    svc.resetDraft();
    rules.text = svc.draft.value.rulesText;
    DfFeedback.toast('Settings reset to Normal (nothing was started or stopped)');
  }

  /// Converts percentage caps into exact absolute values the user can edit.
  void useExactCaps() {
    final (down, up) = d.effectiveCaps(svc.baseline.value);
    edit(d.copyWith(bandwidthMode: BandwidthMode.absolute, downKbps: () => down, upKbps: () => up, offline: false));
    DfFeedback.toast('Computed caps copied to Absolute mode');
  }

  Future<void> acceptAsManual() async {
    final b = svc.baseline.value;
    if (b == null) return;
    await svc.setBaseline(b.asManual());
    DfFeedback.toast('Baseline accepted and labelled Manual');
  }

  Future<void> enterManualBaseline() async {
    final b = await showDialog<SpeedBaseline>(context: Get.context!, builder: (_) => _ManualBaselineDialog(current: svc.baseline.value));
    if (b == null) return;
    try {
      await svc.setBaseline(b);
      DfFeedback.toast('Manual baseline saved');
    } catch (e) {
      Logger.logs('Saving manual baseline failed: $e');
      DfFeedback.toast('The baseline could not be saved', error: true);
    }
  }
}

/// Manual baseline entry. Owns its controllers so they outlive the dialog's exit transition.
class _ManualBaselineDialog extends StatelessWidget {
  const _ManualBaselineDialog({required this.current});
  final SpeedBaseline? current;

  void _save(BuildContext context, _ManualBaselineDialogController c) {
    final b = c.validate();
    if (b != null) Navigator.pop(context, b);
  }

  @override
  Widget build(BuildContext context) => DfLocal<_ManualBaselineDialogController>(
        create: () => _ManualBaselineDialogController(current),
        builder: (c) => AlertDialog(
          title: const Text('Manual baseline'),
          scrollable: true,
          content: Column(mainAxisSize: MainAxisSize.min, children: [
            const Text('Enter known normal throughput in Mbps (a Kbps suffix is accepted). It is labelled Manual, not measured.'),
            const SizedBox(height: 12),
            TextField(key: const ValueKey('baseline-down'), controller: c.down, keyboardType: const TextInputType.numberWithOptions(decimal: true), decoration: InputDecoration(labelText: 'Download (Mbps)', errorText: c.eDown)),
            TextField(key: const ValueKey('baseline-up'), controller: c.up, keyboardType: const TextInputType.numberWithOptions(decimal: true), decoration: InputDecoration(labelText: 'Upload (Mbps)', errorText: c.eUp)),
          ]),
          actions: [
            TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
            FilledButton(onPressed: () => _save(context, c), child: const Text('Save')),
          ],
        ),
      );
}

/// Local state of [_ManualBaselineDialog]: both fields and their errors.
class _ManualBaselineDialogController extends GetxController {
  _ManualBaselineDialogController(this._current);
  final SpeedBaseline? _current;
  late final TextEditingController down;
  late final TextEditingController up;
  String? eDown, eUp;

  @override
  void onInit() {
    super.onInit();
    down = TextEditingController(text: _current?.downKbps == null ? '' : Bandwidth.number(_current!.downKbps!, RateUnit.mbps));
    up = TextEditingController(text: _current?.upKbps == null ? '' : Bandwidth.number(_current!.upKbps!, RateUnit.mbps));
  }

  /// Validates both fields; returns the manual baseline, or null (showing the errors) when invalid.
  SpeedBaseline? validate() {
    final pd = Bandwidth.parse(down.text, RateUnit.mbps);
    final pu = Bandwidth.parse(up.text, RateUnit.mbps);
    eDown = pd.error ?? (pd.kbps == 0 ? 'A baseline must be above 0' : null);
    eUp = pu.error ?? (pu.kbps == 0 ? 'A baseline must be above 0' : null);
    update();
    if (eDown != null || eUp != null) return null;
    return SpeedBaseline(downKbps: pd.kbps, upKbps: pu.kbps, measuredAt: DateTime.now().toUtc(), manual: true, source: 'Manual entry');
  }

  @override
  void onClose() {
    down.dispose();
    up.dispose();
    super.onClose();
  }
}

class AdvancedBinding implements Bindings {
  @override
  void dependencies() => Get.lazyPut(AdvancedController.new);
}

/// NET-S04 Advanced simulation: caps, delay, jitter, loss, cycles, domain/IP/DNS rules, validation.
class AdvancedView extends GetView<AdvancedController> {
  const AdvancedView({super.key});

  @override
  Widget build(BuildContext context) {
    final svc = controller.svc;
    return DfPage(
      title: 'Advanced simulation',
      subtitle: 'Network Lab · edits the draft',
      bottom: DfPrimaryBar(children: [
        OutlinedButton(onPressed: controller.reset, child: const Text('Reset to default')),
        FilledButton(onPressed: () => Get.back<void>(), child: const Text('Done')),
      ]),
      body: Obx(() {
        final d = svc.draft.value;
        final base = svc.baseline.value;
        final now = DateTime.now().toUtc();
        final rules = d.rules;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (d.offline) ...[
              const DfBanner('The Offline preset blocks all scoped traffic. Changing caps, quality or cycles below switches the draft to Custom.', tone: DfTone.warning),
              const SizedBox(height: 12),
            ],
            // ── Bandwidth ──
            DfCard(
              child: CapabilityGate(
                feature: NetFeature.shaping,
                capability: svc.capability(NetFeature.shaping),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text('Bandwidth', style: context.tt.titleMedium),
                    const SizedBox(height: 4),
                    Text('Decimal units: 1 Mbps = 1,000 Kbps. 0 blocks a direction; Unlimited is a separate setting.', style: context.tt.bodySmall),
                    const SizedBox(height: 8),
                    SegmentedButton<BandwidthMode>(
                      segments: const [ButtonSegment(value: BandwidthMode.absolute, label: Text('Absolute')), ButtonSegment(value: BandwidthMode.percentage, label: Text('Percentage'))],
                      selected: {d.bandwidthMode},
                      onSelectionChanged: (s) => controller.edit(d.copyWith(bandwidthMode: s.first, offline: false)),
                    ),
                    const SizedBox(height: 12),
                    if (d.bandwidthMode == BandwidthMode.absolute) ...[
                      RateEditor(label: 'Download cap', kbps: d.downKbps, onChanged: (v) => controller.edit(d.copyWith(downKbps: () => v, offline: false))),
                      const SizedBox(height: 12),
                      RateEditor(label: 'Upload cap', kbps: d.upKbps, onChanged: (v) => controller.edit(d.copyWith(upKbps: () => v, offline: false))),
                    ] else ...[
                      PercentSlider(label: 'Download', percent: d.downPercent, baselineKbps: base?.downKbps, onChanged: (v) => controller.edit(d.copyWith(downPercent: () => v, offline: false))),
                      const SizedBox(height: 8),
                      PercentSlider(label: 'Upload', percent: d.upPercent, baselineKbps: base?.upKbps, onChanged: (v) => controller.edit(d.copyWith(upPercent: () => v, offline: false))),
                      const SizedBox(height: 8),
                      Text('25% means 25% of the baseline remains (not a 25% reduction). Caps are computed from the stored baseline snapshot and only change when you change the baseline.', style: context.tt.bodySmall),
                      const SizedBox(height: 12),
                      _BaselineCard(base: base, now: now),
                      const SizedBox(height: 8),
                      Align(
                        alignment: Alignment.centerLeft,
                        child: TextButton.icon(onPressed: base == null ? null : controller.useExactCaps, icon: const Icon(Icons.edit_note_rounded), label: const Text('Edit computed caps exactly')),
                      ),
                    ],
                  ],
                ),
              ),
            ),
            const SizedBox(height: 12),
            // ── Quality ──
            DfCard(
              child: CapabilityGate(
                feature: NetFeature.latencyLossJitter,
                capability: svc.capability(NetFeature.latencyLossJitter),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text('Connection quality', style: context.tt.titleMedium),
                    const SizedBox(height: 8),
                    DfSliderField(
                      key: const ValueKey('latency'),
                      label: 'Added latency (one-way delay)',
                      value: d.latencyMs.toDouble(),
                      min: 0,
                      max: 2000,
                      divisions: 200,
                      unit: 'ms',
                      onChanged: (v) => controller.edit(d.copyWith(latencyMs: v.round(), offline: false)),
                    ),
                    Text('Extra delay added to each packet of scoped traffic. This is a target, not a measured round-trip time.', style: context.tt.bodySmall),
                    const SizedBox(height: 12),
                    DfSliderField(
                      label: 'Jitter',
                      value: d.jitterMs.toDouble(),
                      min: 0,
                      max: 500,
                      divisions: 100,
                      unit: 'ms',
                      onChanged: (v) => controller.edit(d.copyWith(jitterMs: v.round(), offline: false)),
                    ),
                    Text('Random variation around the added delay; total delay never goes below zero.', style: context.tt.bodySmall),
                    const SizedBox(height: 12),
                    DfSliderField(
                      label: 'Packet loss',
                      value: d.lossPercent,
                      min: 0,
                      max: 100,
                      decimals: 1,
                      divisions: 200,
                      unit: '%',
                      onChanged: (v) => controller.edit(d.copyWith(lossPercent: v, offline: false)),
                    ),
                    Text('Configured drop probability per eligible packet. TCP retransmits lost packets, so the request failure rate you observe differs from this value.', style: context.tt.bodySmall),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 12),
            // ── Intermittent ──
            DfCard(
              child: CapabilityGate(
                feature: NetFeature.intermittent,
                capability: svc.capability(NetFeature.intermittent),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('Intermittent connection'),
                      subtitle: const Text('Alternate connected (shaped) and blocked phases. Starts in the connected phase; the same VPN session is kept.'),
                      value: d.intermittentEnabled && !d.offline,
                      onChanged: (v) => controller.edit(d.copyWith(intermittentEnabled: v, offline: false)),
                    ),
                    if (d.intermittentEnabled && !d.offline) ...[
                      DfSliderField(label: 'Connected phase', value: d.connectedSec.toDouble(), min: 1, max: 600, unit: 's', onChanged: (v) => controller.edit(d.copyWith(connectedSec: v.round()))),
                      DfSliderField(label: 'Blocked phase', value: d.blockedSec.toDouble(), min: 1, max: 600, unit: 's', onChanged: (v) => controller.edit(d.copyWith(blockedSec: v.round()))),
                      SwitchListTile(
                        contentPadding: EdgeInsets.zero,
                        title: const Text('Repeat until stopped'),
                        value: d.repeat == null,
                        onChanged: (v) => controller.edit(d.copyWith(repeat: () => v ? null : 3)),
                      ),
                      if (d.repeat != null)
                        DfSliderField(label: 'Repeat count (cycles)', value: d.repeat!.toDouble(), min: 1, max: 100, unit: '×', onChanged: (v) => controller.edit(d.copyWith(repeat: () => v.round()))),
                    ],
                  ],
                ),
              ),
            ),
            const SizedBox(height: 12),
            // ── Rules ──
            DfCard(
              child: CapabilityGate(
                feature: NetFeature.domainBlocking,
                capability: svc.capability(NetFeature.domainBlocking),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text('Block domains / IPs', style: context.tt.titleMedium),
                    DfTextArea(
                      controller: controller.rules,
                      hint: 'api.example.test\n192.0.2.5\n2001:db8::/32',
                      minLines: 3,
                      maxLines: 8,
                      onChanged: controller.setRules,
                      errorText: rules.errors.isEmpty ? null : rules.errors.entries.map((e) => 'Line ${e.key}: ${e.value}').join('\n'),
                    ),
                    const SizedBox(height: 6),
                    Text('${rules.domains.length} domain(s), ${rules.cidrs.length} IP/CIDR rule(s). One per line; # starts a comment.', style: context.tt.bodySmall),
                    const SizedBox(height: 8),
                    const DfBanner(
                      'Only traffic inside the scoped VPN is matched. Domains are matched from DNS seen by the VPN: cached DNS, shared IPs, encrypted DNS (DoH/DoT), QUIC and encrypted hostnames can limit matching. HTTPS URL paths cannot be blocked without decrypting TLS, which DevFriend never does.',
                      tone: DfTone.info,
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 12),
            DfCard(
              child: CapabilityGate(
                feature: NetFeature.dnsFailure,
                capability: svc.capability(NetFeature.dnsFailure),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text('DNS failure', style: context.tt.titleMedium),
                    const SizedBox(height: 8),
                    DfChoiceChips<DnsFailureMode>(
                      values: DnsFailureMode.values,
                      selected: d.dnsFailure,
                      label: (m) => switch (m) {
                        DnsFailureMode.none => 'Off',
                        DnsFailureMode.timeout => 'Timeout',
                        DnsFailureMode.servfail => 'SERVFAIL',
                        DnsFailureMode.nxdomain => 'NXDOMAIN',
                      },
                      onSelected: (m) => controller.edit(d.copyWith(dnsFailure: m, keepPreset: true)),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      switch (d.dnsFailure) {
                        DnsFailureMode.none => 'DNS queries are forwarded normally.',
                        DnsFailureMode.timeout => 'DNS queries handled by the VPN get no answer.',
                        DnsFailureMode.servfail => 'DNS queries handled by the VPN get a server-failure answer.',
                        DnsFailureMode.nxdomain => 'DNS queries handled by the VPN get a "name does not exist" answer.',
                      },
                      style: context.tt.bodySmall,
                    ),
                    Text('Applies only to plain DNS traffic the VPN handles. Apps using encrypted or private resolvers are not affected.', style: context.tt.bodySmall),
                  ],
                ),
              ),
            ),
            const SizedBox(height: DfTokens.s16),
            Text('Summary: ${d.advancedSummary(base)}', style: context.tt.bodySmall),
          ],
        );
      }),
    );
  }
}

class _BaselineCard extends StatelessWidget {
  const _BaselineCard({required this.base, required this.now});
  final SpeedBaseline? base;
  final DateTime now;

  @override
  Widget build(BuildContext context) {
    final c = Get.find<AdvancedController>();
    final st = base?.status(now) ?? BaselineStatus.missing;
    final (chip, tone) = switch (st) {
      BaselineStatus.fresh => ('Measured', DfTone.success),
      BaselineStatus.manual => ('Manual', DfTone.info),
      BaselineStatus.stale => ('Older than 24 h', DfTone.warning),
      BaselineStatus.missing => ('No baseline', DfTone.warning),
    };
    return NetPanel(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(spacing: 8, runSpacing: 4, crossAxisAlignment: WrapCrossAlignment.center, children: [
            Text('Baseline', style: context.tt.titleSmall),
            NetPill(chip, tone: tone),
          ]),
          const SizedBox(height: 4),
          Text(
            base == null
                ? 'Percentage caps need the last explicitly measured normal throughput. Run a speed test without a simulation, or enter a manual baseline.'
                : '${baselineLabel(base, now)}\n${base!.manual ? 'Entered' : 'Measured'} ${Format.dateTime(base!.measuredAt)} (${Format.relative(base!.measuredAt)})${base!.source == null ? '' : ' · ${base!.source}'}',
            style: context.tt.bodySmall,
          ),
          const SizedBox(height: 6),
          Wrap(spacing: 8, runSpacing: 4, children: [
            TextButton.icon(onPressed: () => Get.toNamed(PageNames.netSpeedTest), icon: const Icon(Icons.speed_rounded), label: const Text('Run speed test')),
            TextButton(onPressed: c.enterManualBaseline, child: const Text('Enter manual baseline')),
            if (st == BaselineStatus.stale) TextButton(onPressed: c.acceptAsManual, child: const Text('Accept as Manual')),
          ]),
        ],
      ),
    );
  }
}
