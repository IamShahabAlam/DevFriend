import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../../domain/platform/capability.dart';
import '../../../app/config/tokens.dart';
import '../../../app/utils/custom_widgets/df_components.dart';
import '../../../app/utils/custom_widgets/df_local.dart';
import '../../../domain/network_lab/bandwidth.dart';
import '../../../domain/network_lab/net_draft.dart';

/// Wraps a simulation control with the engine's capability for that feature. Unsupported controls are
/// shown disabled with the reason (never hidden, never pretending to work).
class CapabilityGate extends StatelessWidget {
  const CapabilityGate({super.key, required this.feature, required this.capability, required this.child, this.showAvailable = true});
  final NetFeature feature;
  final Capability capability;
  final Widget child;
  final bool showAvailable;

  @override
  Widget build(BuildContext context) {
    final enabled = controlEnabled(capability);
    final showChip = showAvailable || capability.status != CapabilityStatus.available;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (showChip)
          Padding(
            padding: const EdgeInsets.only(bottom: 6),
            child: Wrap(
              spacing: 8,
              runSpacing: 4,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text(feature.label, style: context.tt.labelMedium?.copyWith(color: context.df.textMuted)),
                NetPill.capability(capability.status),
              ],
            ),
          ),
        if (capability.reason != null && capability.status != CapabilityStatus.available)
          Padding(padding: const EdgeInsets.only(bottom: 8), child: Text(capability.reason!, style: context.tt.bodySmall?.copyWith(color: context.df.textMuted))),
        Semantics(
          enabled: enabled,
          child: IgnorePointer(ignoring: !enabled, child: Opacity(opacity: enabled ? 1 : 0.45, child: child)),
        ),
      ],
    );
  }
}

/// Absolute cap editor: number + Kbps/Mbps unit + an explicit Unlimited switch (0 = block, never unlimited).
class RateEditor extends StatelessWidget {
  const RateEditor({super.key, required this.label, required this.kbps, required this.onChanged, this.enabled = true});
  final String label;
  final int? kbps;
  final ValueChanged<int?> onChanged;
  final bool enabled;

  void _commit(RateEditorController c) {
    final r = c.commit();
    if (r.isValid) onChanged(r.kbps);
  }

  @override
  Widget build(BuildContext context) {
    final unlimited = kbps == null;
    return DfLocal<RateEditorController>(
      create: () => RateEditorController(kbps),
      didUpdate: (c) => c.sync(kbps),
      builder: (c) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text(label, style: context.tt.titleSmall),
              MergeSemantics(
                child: Row(mainAxisSize: MainAxisSize.min, children: [
                  Flexible(child: Text('Unlimited', style: context.tt.bodySmall)),
                  Switch(
                    value: unlimited,
                    onChanged: enabled ? (v) => onChanged(v ? null : 1000) : null,
                  ),
                ]),
              ),
            ],
          ),
          if (!unlimited)
            Wrap(
              spacing: 8,
              runSpacing: 4,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                SizedBox(
                  width: 150,
                  child: TextField(
                    key: ValueKey('rate-$label'),
                    controller: c.text,
                    enabled: enabled,
                    keyboardType: const TextInputType.numberWithOptions(decimal: true),
                    decoration: InputDecoration(isDense: true, errorText: c.error, errorMaxLines: 3, helperText: kbps == 0 ? '0 blocks this direction' : null),
                    onSubmitted: (_) => _commit(c),
                    onEditingComplete: () => _commit(c),
                    onTapOutside: (_) => _commit(c),
                  ),
                ),
                SegmentedButton<RateUnit>(
                  showSelectedIcon: false,
                  segments: [for (final u in RateUnit.values) ButtonSegment(value: u, label: Text(u.label))],
                  selected: {c.unit},
                  onSelectionChanged: enabled
                      ? (s) {
                          c.setUnit(s.first);
                          _commit(c);
                        }
                      : null,
                ),
              ],
            )
          else
            Text('No cap in this direction', style: context.tt.bodySmall?.copyWith(color: context.df.textMuted)),
        ],
      ),
    );
  }
}

/// Local state of one [RateEditor]: the typed number, its unit and the parse error.
class RateEditorController extends GetxController {
  RateEditorController(this._kbps);
  int? _kbps;
  late RateUnit unit;
  late final TextEditingController text;
  String? error;

  @override
  void onInit() {
    super.onInit();
    unit = _kbps == null ? RateUnit.mbps : Bandwidth.unitFor(_kbps!);
    text = TextEditingController(text: _kbps == null ? '' : Bandwidth.number(_kbps!, unit));
  }

  /// Shows the parent's new value unless it is what is already typed.
  void sync(int? kbps) {
    if (kbps == _kbps) return;
    _kbps = kbps;
    final parsed = Bandwidth.parse(text.text, unit);
    if (kbps == null) {
      text.text = '';
    } else if (parsed.kbps != kbps) {
      unit = Bandwidth.unitFor(kbps);
      text.text = Bandwidth.number(kbps, unit);
    }
    error = null;
  }

  void setUnit(RateUnit u) {
    unit = u;
    update();
  }

  /// Parses the typed value in the current unit and shows its error, if any.
  RateParse commit() {
    final r = Bandwidth.parse(text.text, unit);
    error = r.error;
    update();
    return r;
  }

  @override
  void onClose() {
    text.dispose();
    super.onClose();
  }
}

/// Main speed slider over practical steps from Block (0) to Unlimited, with the exact value always shown.
class CapStepSlider extends StatelessWidget {
  const CapStepSlider({super.key, required this.label, required this.kbps, required this.onChanged});
  final String label;
  final int? kbps;
  final ValueChanged<int?> onChanged;

  static const steps = <int?>[0, 64, 128, 256, 384, 512, 768, 1000, 1500, 2000, 3000, 5000, 10000, 20000, 50000, 100000, 200000, 500000, 1000000, null];

  static int indexOf(int? kbps) {
    if (kbps == null) return steps.length - 1;
    var best = 0;
    for (var i = 0; i < steps.length - 1; i++) {
      if ((steps[i]! - kbps).abs() < (steps[best]! - kbps).abs()) best = i;
    }
    return best;
  }

  @override
  Widget build(BuildContext context) {
    final idx = indexOf(kbps);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(
          spacing: 12,
          alignment: WrapAlignment.spaceBetween,
          children: [
            Text(label, style: context.tt.titleSmall),
            Text(Bandwidth.label(kbps), style: context.tt.titleSmall?.copyWith(color: context.cs.primary, fontWeight: FontWeight.w700)),
          ],
        ),
        Slider(
          value: idx.toDouble(),
          min: 0,
          max: (steps.length - 1).toDouble(),
          divisions: steps.length - 1,
          label: Bandwidth.label(steps[idx]),
          semanticFormatterCallback: (v) => Bandwidth.label(steps[v.round()]),
          onChanged: (v) => onChanged(steps[v.round()]),
        ),
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Flexible(child: Text('Block', style: context.tt.labelSmall?.copyWith(color: context.df.textMuted))),
            Flexible(child: Text('Unlimited', textAlign: TextAlign.end, style: context.tt.labelSmall?.copyWith(color: context.df.textMuted))),
          ],
        ),
      ],
    );
  }
}

/// Small rounded panel used inside cards.
class NetPanel extends StatelessWidget {
  const NetPanel({super.key, required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) => Container(
        width: double.infinity,
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(color: context.df.surfaceMuted, borderRadius: BorderRadius.circular(DfTokens.rMedium)),
        child: child,
      );
}

String baselineLabel(SpeedBaseline? b, DateTime nowUtc) {
  if (b == null) return 'No baseline yet';
  final parts = '↓ ${Bandwidth.label(b.downKbps)} · ↑ ${Bandwidth.label(b.upKbps)}';
  return switch (b.status(nowUtc)) {
    BaselineStatus.manual => 'Manual baseline: $parts',
    BaselineStatus.stale => 'Measured baseline (older than 24 h): $parts',
    BaselineStatus.fresh => 'Measured baseline: $parts',
    BaselineStatus.missing => 'No baseline yet',
  };
}

/// Status pill whose text wraps instead of overflowing (long labels at 320 px / 200% text scale).
/// Same colours as [DfStatusChip]; the text always carries the meaning.
class NetPill extends StatelessWidget {
  const NetPill(this.label, {super.key, this.tone = DfTone.neutral});

  factory NetPill.capability(CapabilityStatus s) => NetPill(s.label, tone: switch (s) {
        CapabilityStatus.available => DfTone.success,
        CapabilityStatus.running => DfTone.info,
        CapabilityStatus.setupRequired || CapabilityStatus.limited => DfTone.warning,
        CapabilityStatus.notSupported => DfTone.neutral,
        CapabilityStatus.interrupted => DfTone.error,
      });
  final String label;
  final DfTone tone;

  @override
  Widget build(BuildContext context) {
    final df = context.df;
    final (fg, bg) = switch (tone) {
      DfTone.neutral => (df.textMuted, df.surfaceMuted),
      DfTone.info => (df.info, df.infoBg),
      DfTone.success => (df.success, df.successBg),
      DfTone.warning => (df.warning, df.warningBg),
      DfTone.error => (df.error, df.errorBg),
    };
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(DfTokens.rSmall)),
      child: Text(label, style: TextStyle(color: fg, fontSize: 12, fontWeight: FontWeight.w600)),
    );
  }
}
