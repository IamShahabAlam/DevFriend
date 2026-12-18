import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import '../../../app/utils/custom_functions/logger.dart';
import '../../../app/config/app_theme.dart';
import '../../../app/config/tokens.dart';
import '../../../app/utils/custom_widgets/df_components.dart';
import '../../../app/utils/custom_widgets/df_io.dart';

/// Shared building blocks for the KIT-S02 utility template: input card, labelled fields, result
/// card with Copy/Share/Save/Reset, inline errors, example loader and the network notice.

/// Labelled form section ("Mode", "Algorithm", ...).
class KitField extends StatelessWidget {
  const KitField({super.key, required this.label, required this.child, this.help});
  final String label;
  final Widget child;
  final String? help;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label, style: context.tt.titleSmall),
          const SizedBox(height: 6),
          child,
          if (help != null) Padding(padding: const EdgeInsets.only(top: 4), child: Text(help!, style: context.tt.bodySmall?.copyWith(color: context.df.textMuted))),
        ],
      ),
    );
  }
}

/// Wrapping single-select chips (wrap instead of horizontal scroll so every option is visible at
/// 320 px and 200% text).
class KitChoice<T> extends StatelessWidget {
  const KitChoice({super.key, required this.values, required this.selected, required this.label, required this.onSelected});
  final List<T> values;
  final T selected;
  final String Function(T) label;
  final ValueChanged<T> onSelected;

  @override
  Widget build(BuildContext context) {
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        for (final v in values)
          ChoiceChip(
            label: Text(label(v)),
            selected: v == selected,
            onSelected: (_) => onSelected(v),
            selectedColor: context.df.infoBg,
            side: BorderSide(color: v == selected ? context.cs.primary : context.df.border),
            labelStyle: TextStyle(color: v == selected ? context.cs.primary : context.df.text, fontWeight: FontWeight.w600),
          ),
      ],
    );
  }
}

/// Dropdown that never overflows (expanded, ellipsized items).
class KitDropdown<T> extends StatelessWidget {
  const KitDropdown({super.key, required this.values, required this.value, required this.label, required this.onChanged, this.semanticLabel});
  final List<T> values;
  final T value;
  final String Function(T) label;
  final ValueChanged<T> onChanged;
  final String? semanticLabel;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      label: semanticLabel,
      child: InputDecorator(
        decoration: const InputDecoration(contentPadding: EdgeInsets.symmetric(horizontal: 12, vertical: 4)),
        child: DropdownButtonHideUnderline(
          child: DropdownButton<T>(
            value: value,
            isExpanded: true,
            items: [for (final v in values) DropdownMenuItem<T>(value: v, child: Text(label(v), overflow: TextOverflow.ellipsis))],
            onChanged: (v) {
              if (v != null) onChanged(v);
            },
          ),
        ),
      ),
    );
  }
}

class KitSwitch extends StatelessWidget {
  const KitSwitch({super.key, required this.title, required this.value, required this.onChanged, this.subtitle});
  final String title;
  final String? subtitle;
  final bool value;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    return SwitchListTile(
      contentPadding: EdgeInsets.zero,
      title: Text(title, style: context.tt.bodyLarge),
      subtitle: subtitle == null ? null : Text(subtitle!, style: context.tt.bodySmall),
      value: value,
      onChanged: onChanged,
    );
  }
}

/// "Load example" (fictional data, never auto-run).
class KitExampleButton extends StatelessWidget {
  const KitExampleButton({super.key, required this.onPressed, this.label = 'Load example'});
  final VoidCallback onPressed;
  final String label;

  @override
  Widget build(BuildContext context) {
    return Align(
      alignment: Alignment.centerLeft,
      child: TextButton.icon(onPressed: onPressed, icon: const Icon(Icons.lightbulb_outline_rounded, size: 18), label: Text(label)),
    );
  }
}

/// Header row used at the top of each tool (icon + short description).
class KitIntro extends StatelessWidget {
  const KitIntro({super.key, required this.icon, required this.text});
  final IconData icon;
  final String text;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Row(
        children: [
          DfIconBadge(icon, module: 'KIT'),
          const SizedBox(width: 12),
          Expanded(child: Text(text, style: context.tt.bodyMedium?.copyWith(color: context.df.textMuted))),
        ],
      ),
    );
  }
}

/// Placeholder before the first run ("Result appears here").
class KitResultPlaceholder extends StatelessWidget {
  const KitResultPlaceholder({super.key, this.message = 'Enter your input and use the primary action.'});
  final String message;

  @override
  Widget build(BuildContext context) {
    return DfEmptyState(icon: Icons.code_rounded, title: 'Result appears here', message: message);
  }
}

/// Status pill that looks like [DfStatusChip] but lets long labels (result summaries, user tags)
/// wrap instead of overflowing at 320 px / 200% text.
class KitChip extends StatelessWidget {
  const KitChip(this.label, {super.key, this.tone = DfTone.neutral});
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

/// Result card: title, status chip, body and the shared output actions.
class KitResultCard extends StatelessWidget {
  const KitResultCard({
    super.key,
    required this.children,
    this.title = 'Result',
    this.status,
    this.statusTone = DfTone.success,
    this.onCopy,
    this.onShare,
    this.onSave,
    this.onReset,
    this.extraActions = const [],
  });
  final String title;
  final String? status;
  final DfTone statusTone;
  final List<Widget> children;
  final VoidCallback? onCopy, onShare, onSave, onReset;
  final List<Widget> extraActions;

  @override
  Widget build(BuildContext context) {
    final hasActions = onCopy != null || onShare != null || onSave != null || onReset != null || extraActions.isNotEmpty;
    return DfCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 8,
            runSpacing: 6,
            children: [
              Semantics(header: true, child: Text(title, style: context.tt.titleMedium?.copyWith(fontWeight: FontWeight.w700))),
              if (status != null) KitChip(status!, tone: statusTone),
            ],
          ),
          const SizedBox(height: 12),
          ...children,
          if (hasActions) ...[
            const SizedBox(height: 12),
            DfOutputActions(onCopy: onCopy, onShare: onShare, onSave: onSave, onReset: onReset, extra: extraActions),
          ],
        ],
      ),
    );
  }
}

/// Inline error with optional technical detail (never a red screen).
class KitError extends StatelessWidget {
  const KitError(this.message, {super.key, this.title, this.detail, this.action, this.onAction});
  final String message;
  final String? title;
  final String? detail;
  final String? action;
  final VoidCallback? onAction;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        DfBanner(message, title: title, tone: DfTone.error, action: action, onAction: onAction),
        if (detail != null && detail!.isNotEmpty) ...[
          const SizedBox(height: 8),
          Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(color: context.df.surfaceMuted, borderRadius: BorderRadius.circular(DfTokens.rSmall)),
            child: SelectableText(detail!, style: AppTheme.mono(context, size: 12)),
          ),
        ],
      ],
    );
  }
}

/// Shown before a network tool runs: which host will be contacted and how.
class KitNetworkNotice extends StatelessWidget {
  const KitNetworkNotice({super.key, required this.message});
  final String message;

  @override
  Widget build(BuildContext context) => DfBanner(message, title: 'Contacts the host you enter', tone: DfTone.warning, icon: Icons.public_rounded);
}

/// Progress row with a text percentage (not colour-only) and optional Cancel.
class KitProgress extends StatelessWidget {
  const KitProgress({super.key, required this.label, this.value, this.onCancel});
  final String label;
  final double? value;
  final VoidCallback? onCancel;

  @override
  Widget build(BuildContext context) {
    return DfCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(child: Text(value == null ? label : '$label ${(value! * 100).clamp(0, 100).toStringAsFixed(0)}%', style: context.tt.bodyMedium)),
              if (onCancel != null) TextButton(onPressed: onCancel, child: const Text('Cancel')),
            ],
          ),
          const SizedBox(height: 8),
          LinearProgressIndicator(value: value, semanticsLabel: label, semanticsValue: value == null ? null : '${(value! * 100).round()}%'),
        ],
      ),
    );
  }
}

/// Mono text output with a soft cap: very long output is truncated for display (Copy/Share still
/// use the full text).
class KitOutputText extends StatelessWidget {
  const KitOutputText(this.text, {super.key, this.maxChars = 60000});
  final String text;
  final int maxChars;

  @override
  Widget build(BuildContext context) {
    final cut = text.length > maxChars;
    return DfCodeBlock(cut ? text.substring(0, maxChars) : text,
        truncatedNote: cut ? 'Showing the first ${maxChars ~/ 1000}k of ${(text.length / 1000).toStringAsFixed(0)}k characters. Copy, Share and Save use the full output.' : null);
  }
}

/// File helpers shared by the tools (pick, save a copy).
class KitFiles {
  KitFiles._();

  /// Lets the user pick one file. Returns null when cancelled; throws on platform errors.
  static Future<PlatformFile?> pick({FileType type = FileType.any, List<String>? extensions}) async {
    final r = await FilePicker.platform.pickFiles(type: type, allowedExtensions: extensions);
    if (r == null || r.files.isEmpty) return null;
    return r.files.single;
  }

  /// Reads a picked file with a size limit. Returns null (after a toast) when too big or unreadable.
  static Future<Uint8List?> readLimited(PlatformFile f, {required int maxBytes, String what = 'file'}) async {
    if (f.size > maxBytes) {
      DfFeedback.toast('This $what is ${(f.size / 1e6).toStringAsFixed(1)} MB; the limit here is ${(maxBytes / 1e6).toStringAsFixed(0)} MB.', error: true);
      return null;
    }
    try {
      if (f.bytes != null) return f.bytes;
      if (f.path == null) throw const FileSystemException('No path');
      return await File(f.path!).readAsBytes();
    } catch (e) {
      Logger.logs('KitFiles.readLimited: $e');
      DfFeedback.toast('The $what could not be read.', error: true);
      return null;
    }
  }

  /// Saves a copy through the system save dialog; falls back to the share sheet where the platform
  /// has no save dialog. Never overwrites the source.
  static Future<void> saveCopy(Uint8List bytes, String fileName, {String? mime}) async {
    try {
      final path = await FilePicker.platform.saveFile(fileName: fileName, bytes: bytes);
      if (path != null) DfFeedback.toast('Saved $fileName');
    } catch (e) {
      Logger.logs('KitFiles.saveCopy: $e');
      await DfFeedback.shareBytes(bytes, fileName, mime: mime);
    }
  }
}
