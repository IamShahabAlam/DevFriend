import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../../domain/platform/capability.dart';
import '../../config/tokens.dart';
import 'df_local.dart';

/// Bordered surface card.
class DfCard extends StatelessWidget {
  const DfCard({super.key, required this.child, this.padding = const EdgeInsets.all(12), this.onTap, this.color});
  final Widget child;
  final EdgeInsets padding;
  final VoidCallback? onTap;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    return Card(
      color: color,
      clipBehavior: Clip.antiAlias,
      child: InkWell(onTap: onTap, child: Padding(padding: padding, child: child)),
    );
  }
}

/// Section title with optional trailing action (e.g. "View all").
class DfSectionHeader extends StatelessWidget {
  const DfSectionHeader(this.title, {super.key, this.action, this.onAction, this.padding = const EdgeInsets.fromLTRB(0, 12, 0, 6)});
  final String title;
  final String? action;
  final VoidCallback? onAction;
  final EdgeInsets padding;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: padding,
      child: Row(
        children: [
          Expanded(child: Semantics(header: true, child: Text(title, style: context.tt.titleMedium?.copyWith(fontWeight: FontWeight.w700)))),
          if (action != null) TextButton(onPressed: onAction, child: Text(action!)),
        ],
      ),
    );
  }
}

/// Rounded tinted icon used for modules/tools.
class DfIconBadge extends StatelessWidget {
  const DfIconBadge(this.icon, {super.key, this.module = 'NET', this.size = 34});
  final IconData icon;
  final String module;
  final double size;

  @override
  Widget build(BuildContext context) {
    final a = context.df.module(module);
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(color: a.bg, borderRadius: BorderRadius.circular(DfTokens.rMedium)),
      child: Icon(icon, color: a.fg, size: size * 0.55),
    );
  }
}

/// A card containing divided rows.
class DfListGroup extends StatelessWidget {
  const DfListGroup({super.key, required this.children});
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    return Card(
      clipBehavior: Clip.antiAlias,
      child: Column(children: [for (var i = 0; i < children.length; i++) ...[if (i > 0) const Divider(indent: 12, endIndent: 12), children[i]]]),
    );
  }
}

/// Small icon button for rows: 36 px wide, compact, with a tooltip.
class DfRowIcon extends StatelessWidget {
  const DfRowIcon(this.icon, {super.key, required this.tooltip, required this.onPressed, this.color, this.selected = false});
  final IconData icon;
  final String tooltip;
  final VoidCallback? onPressed;
  final Color? color;
  final bool selected;

  @override
  Widget build(BuildContext context) => IconButton(
        tooltip: tooltip,
        onPressed: onPressed,
        isSelected: selected,
        padding: EdgeInsets.zero,
        constraints: const BoxConstraints.tightFor(width: 36, height: 40),
        style: IconButton.styleFrom(tapTargetSize: MaterialTapTargetSize.shrinkWrap),
        icon: Icon(icon, size: 20, color: color ?? (selected ? context.cs.primary : context.df.textMuted)),
      );
}

/// Two related controls side by side; stacked when the space per control gets too small (narrow phones,
/// large text).
class DfPair extends StatelessWidget {
  const DfPair(this.first, this.second, {super.key, this.minWidth = 300, this.gap = 8, this.flex = (1, 1)});
  final Widget first;
  final Widget second;
  final double minWidth;
  final double gap;
  final (int, int) flex;

  /// Whether [width] is enough for a pair at the current text size.
  static bool fits(BuildContext context, double width, [double minWidth = 300]) => width / MediaQuery.textScalerOf(context).scale(1) >= minWidth;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
        builder: (context, box) => fits(context, box.maxWidth, minWidth)
            ? Row(crossAxisAlignment: CrossAxisAlignment.start, children: [Expanded(flex: flex.$1, child: first), SizedBox(width: gap), Expanded(flex: flex.$2, child: second)])
            : Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [first, SizedBox(height: gap), second]),
      );
}

/// Standard navigation/info row.
class DfTile extends StatelessWidget {
  const DfTile({super.key, required this.title, this.subtitle, this.leading, this.trailing, this.onTap, this.module = 'KIT', this.icon, this.dense = false});
  final String title;
  final String? subtitle;
  final Widget? leading;
  final Widget? trailing;
  final VoidCallback? onTap;
  final String module;
  final IconData? icon;
  final bool dense;

  @override
  Widget build(BuildContext context) {
    return ListTile(
      contentPadding: const EdgeInsets.symmetric(horizontal: 12),
      horizontalTitleGap: 12,
      leading: leading ?? (icon == null ? null : DfIconBadge(icon!, module: module)),
      title: Text(title, style: context.tt.titleSmall),
      subtitle: subtitle == null ? null : Text(subtitle!, style: context.tt.bodySmall),
      trailing: trailing ?? (onTap != null ? Icon(Icons.chevron_right_rounded, color: context.df.textMuted) : null),
      onTap: onTap,
      dense: dense,
    );
  }
}

/// Label/value/unit statistic tile (e.g. "Download 96.4 Mbps").
class DfStatTile extends StatelessWidget {
  const DfStatTile({super.key, required this.label, required this.value, this.unit, this.caption, this.onTap});
  final String label;
  final String value;
  final String? unit;
  final String? caption;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: context.df.surfaceMuted,
      borderRadius: BorderRadius.circular(DfTokens.rMedium),
      child: InkWell(
        borderRadius: BorderRadius.circular(DfTokens.rMedium),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          child: Semantics(
            label: '$label $value ${unit ?? ''}',
            excludeSemantics: true,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(label, style: context.tt.bodySmall),
                const SizedBox(height: 2),
                Text.rich(
                  TextSpan(children: [
                    TextSpan(text: value, style: context.tt.titleLarge?.copyWith(fontWeight: FontWeight.w700)),
                    if (unit != null) TextSpan(text: ' $unit', style: context.tt.bodySmall?.copyWith(fontWeight: FontWeight.w600)),
                  ]),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                if (caption != null) ...[const SizedBox(height: 2), Text(caption!, style: context.tt.bodySmall, maxLines: 2)],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

enum DfTone { neutral, info, success, warning, error }

extension _ToneColors on DfTone {
  (Color, Color) colors(DfColors c) => switch (this) {
        DfTone.neutral => (c.textMuted, c.surfaceMuted),
        DfTone.info => (c.info, c.infoBg),
        DfTone.success => (c.success, c.successBg),
        DfTone.warning => (c.warning, c.warningBg),
        DfTone.error => (c.error, c.errorBg),
      };
}

/// Small status pill ("Online", "Running", "Not supported"). Text always carries the meaning.
class DfStatusChip extends StatelessWidget {
  const DfStatusChip(this.label, {super.key, this.tone = DfTone.neutral, this.icon});
  final String label;
  final DfTone tone;
  final IconData? icon;

  factory DfStatusChip.capability(CapabilityStatus s) => DfStatusChip(s.label, tone: switch (s) {
        CapabilityStatus.available => DfTone.success,
        CapabilityStatus.running => DfTone.info,
        CapabilityStatus.setupRequired || CapabilityStatus.limited => DfTone.warning,
        CapabilityStatus.notSupported => DfTone.neutral,
        CapabilityStatus.interrupted => DfTone.error,
      });

  @override
  Widget build(BuildContext context) {
    final (fg, bg) = tone.colors(context.df);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(DfTokens.rSmall)),
      // A Wrap (not a Row): at large text scales in narrow space the label wraps instead of overflowing.
      child: Wrap(
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: 4,
        children: [
          if (icon != null) Icon(icon, size: 14, color: fg),
          Text(label, style: TextStyle(color: fg, fontSize: 12, fontWeight: FontWeight.w600)),
        ],
      ),
    );
  }
}

/// Inline message banner (info/warning/error/success) with optional action.
class DfBanner extends StatelessWidget {
  const DfBanner(this.message, {super.key, this.tone = DfTone.info, this.title, this.action, this.onAction, this.icon});
  final String message;
  final String? title;
  final DfTone tone;
  final String? action;
  final VoidCallback? onAction;
  final IconData? icon;

  @override
  Widget build(BuildContext context) {
    final (fg, bg) = tone.colors(context.df);
    final ic = icon ??
        switch (tone) {
          DfTone.success => Icons.check_circle_outline_rounded,
          DfTone.warning => Icons.warning_amber_rounded,
          DfTone.error => Icons.error_outline_rounded,
          _ => Icons.info_outline_rounded,
        };
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(DfTokens.rMedium)),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(ic, color: fg, size: 18),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (title != null) Text(title!, style: TextStyle(color: fg, fontWeight: FontWeight.w700)),
                Text(message, style: TextStyle(color: context.df.text, fontSize: 13, height: 1.35)),
                if (action != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: TextButton(style: TextButton.styleFrom(padding: EdgeInsets.zero, minimumSize: const Size(48, 32), foregroundColor: fg), onPressed: onAction, child: Text(action!)),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// Renders a runtime [Capability] as a banner with its reason and action.
class DfCapabilityBanner extends StatelessWidget {
  const DfCapabilityBanner(this.capability, {super.key, this.feature, this.onAction});
  final Capability capability;
  final String? feature;
  final VoidCallback? onAction;

  @override
  Widget build(BuildContext context) {
    final tone = switch (capability.status) {
      CapabilityStatus.available || CapabilityStatus.running => DfTone.success,
      CapabilityStatus.setupRequired || CapabilityStatus.limited => DfTone.warning,
      CapabilityStatus.interrupted => DfTone.error,
      CapabilityStatus.notSupported => DfTone.neutral,
    };
    return DfBanner(
      capability.reason ?? capability.status.label,
      title: feature == null ? capability.status.label : '$feature: ${capability.status.label}',
      tone: tone,
      // Without a handler the hint stays in the text; a button that can never be pressed only confuses.
      action: onAction == null ? null : capability.action,
      onAction: onAction,
    );
  }
}

/// Empty / no-results / error / permission state with an optional action (never a blank screen).
class DfEmptyState extends StatelessWidget {
  const DfEmptyState({super.key, required this.icon, required this.title, required this.message, this.action, this.onAction});
  final IconData icon;
  final String title;
  final String message;
  final String? action;
  final VoidCallback? onAction;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 16, horizontal: 12),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 44,
            height: 44,
            decoration: BoxDecoration(color: context.df.surfaceMuted, shape: BoxShape.circle),
            child: Icon(icon, size: 22, color: context.df.textMuted),
          ),
          const SizedBox(height: 8),
          Text(title, style: context.tt.titleMedium, textAlign: TextAlign.center),
          const SizedBox(height: 2),
          Text(message, style: context.tt.bodySmall?.copyWith(color: context.df.textMuted), textAlign: TextAlign.center),
          if (action != null) ...[const SizedBox(height: 8), FilledButton.tonal(onPressed: onAction, child: Text(action!))],
        ],
      ),
    );
  }
}

/// Horizontally scrolling single-select chips (presets, modes).
class DfChoiceChips<T> extends StatelessWidget {
  const DfChoiceChips({super.key, required this.values, required this.selected, required this.label, required this.onSelected});
  final List<T> values;
  final T? selected;
  final String Function(T) label;
  final ValueChanged<T> onSelected;

  @override
  Widget build(BuildContext context) {
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        children: [
          for (final v in values)
            Padding(
              padding: const EdgeInsets.only(right: 6),
              child: ChoiceChip(
                label: Text(label(v)),
                selected: v == selected,
                onSelected: (_) => onSelected(v),
                selectedColor: context.df.infoBg,
                side: BorderSide(color: v == selected ? context.cs.primary : context.df.border),
                labelStyle: TextStyle(fontFamily: DfTokens.fontFamily, fontSize: 13, color: v == selected ? context.cs.primary : context.df.text, fontWeight: FontWeight.w600),
              ),
            ),
        ],
      ),
    );
  }
}

/// Collapsible "Advanced" section that shows a summary of active settings while collapsed (spec §3.4).
class DfAdvancedSection extends StatelessWidget {
  const DfAdvancedSection({super.key, required this.title, required this.children, this.summary, this.initiallyExpanded = false});
  final String title;
  final String? summary;
  final List<Widget> children;
  final bool initiallyExpanded;

  @override
  Widget build(BuildContext context) {
    return Card(
      clipBehavior: Clip.antiAlias,
      child: Theme(
        data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
        child: ExpansionTile(
          initiallyExpanded: initiallyExpanded,
          leading: const Icon(Icons.tune_rounded),
          title: Text(title, style: context.tt.titleSmall),
          subtitle: summary == null ? null : Text(summary!, style: context.tt.bodySmall),
          tilePadding: const EdgeInsets.symmetric(horizontal: 12),
          childrenPadding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
          children: children,
        ),
      ),
    );
  }
}

/// Labelled slider with an editable numeric field (accessible input, spec §3.4).
class DfSliderField extends StatelessWidget {
  const DfSliderField({
    super.key,
    required this.label,
    required this.value,
    required this.min,
    required this.max,
    required this.onChanged,
    this.unit = '',
    this.decimals = 0,
    this.divisions,
  });
  final String label;
  final double value;
  final double min;
  final double max;
  final String unit;
  final int decimals;
  final int? divisions;
  final ValueChanged<double> onChanged;

  String _fmt(double v) => v.toStringAsFixed(decimals);

  void _submit(DfSliderFieldController c, String s) {
    final v = double.tryParse(s.trim());
    if (v == null || !v.isFinite) return c.setError('Enter a number');
    if (v < min || v > max) return c.setError('Range ${_fmt(min)}–${_fmt(max)}');
    c.setError(null);
    onChanged(v);
  }

  @override
  Widget build(BuildContext context) {
    return DfLocal<DfSliderFieldController>(
      create: () => DfSliderFieldController(value, _fmt(value)),
      didUpdate: (c) => c.sync(value, _fmt(value)),
      builder: (c) => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(child: Text(label, style: context.tt.titleSmall)),
              SizedBox(
                width: 96,
                child: TextField(
                  controller: c.text,
                  textAlign: TextAlign.right,
                  keyboardType: const TextInputType.numberWithOptions(decimal: true),
                  decoration: InputDecoration(suffixText: unit, errorText: c.error, isDense: true),
                  onSubmitted: (s) => _submit(c, s),
                  onEditingComplete: () => _submit(c, c.text.text),
                ),
              ),
            ],
          ),
          SizedBox(
            height: 36,
            child: Slider(
            value: value.clamp(min, max),
            min: min,
            max: max,
            divisions: divisions,
            label: '${_fmt(value)} $unit',
            semanticFormatterCallback: (v) => '${_fmt(v)} $unit',
            onChanged: (v) {
              c.text.text = _fmt(v);
              c.setError(null);
              onChanged(double.parse(_fmt(v)));
            },
          )),
        ],
      ),
    );
  }
}

/// Local state of one [DfSliderField]: the typed number and its validation error.
class DfSliderFieldController extends GetxController {
  DfSliderFieldController(this._value, this._initialText);
  double _value;
  final String _initialText;
  late final TextEditingController text;
  String? error;

  @override
  void onInit() {
    super.onInit();
    text = TextEditingController(text: _initialText);
  }

  /// Shows a new [value] from the parent unless the field already holds that number.
  void sync(double value, String formatted) {
    if (_value != value && double.tryParse(text.text) != value) text.text = formatted;
    _value = value;
  }

  void setError(String? message) {
    error = message;
    update();
  }

  @override
  void onClose() {
    text.dispose();
    super.onClose();
  }
}
