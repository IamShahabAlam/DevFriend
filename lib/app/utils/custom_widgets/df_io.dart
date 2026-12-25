import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:get/get.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

import '../../config/app_theme.dart';
import '../../config/tokens.dart';

/// Shared feedback for Copy / Share / Save (one pattern everywhere, spec §3.4).
class DfFeedback {
  DfFeedback._();

  static void toast(String message, {bool error = false}) {
    final ctx = Get.context;
    if (ctx == null) return;
    final m = ScaffoldMessenger.maybeOf(ctx);
    m?.hideCurrentSnackBar();
    m?.showSnackBar(SnackBar(
      content: Text(message),
      backgroundColor: error ? ctx.df.error : null,
      duration: const Duration(seconds: 2),
    ));
  }

  /// Copies to the clipboard. The OS cannot be relied on to clear it later, so we never claim it does.
  static Future<void> copy(String text, {String what = 'Value'}) async {
    await Clipboard.setData(ClipboardData(text: text));
    toast('$what copied');
  }

  static Future<void> shareText(String text, {String? subject}) async {
    try {
      await SharePlus.instance.share(ShareParams(text: text, subject: subject));
    } catch (e) {
      toast('Could not open the share sheet', error: true);
    }
  }

  /// Writes [bytes] to a temporary file and opens the share sheet (temp files are cleaned on next launch).
  static Future<void> shareBytes(List<int> bytes, String fileName, {String? mime}) async {
    try {
      final dir = await shareTempDir();
      final f = File('${dir.path}/$fileName');
      await f.writeAsBytes(bytes, flush: true);
      await SharePlus.instance.share(ShareParams(files: [XFile(f.path, mimeType: mime)], fileNameOverrides: [fileName]));
    } catch (e) {
      toast('Could not share the file', error: true);
    }
  }

  static Future<Directory> shareTempDir() async {
    final dir = Directory('${(await getTemporaryDirectory()).path}/share');
    if (!await dir.exists()) await dir.create(recursive: true);
    return dir;
  }

  /// Next-launch cleanup of temporary share files (spec §4.3).
  static Future<void> cleanTemp() async {
    try {
      final dir = Directory('${(await getTemporaryDirectory()).path}/share');
      if (await dir.exists()) await dir.delete(recursive: true);
    } catch (_) {}
  }

  static Future<bool> confirm(String title, String message, {String confirm = 'Confirm', bool destructive = false}) async {
    final ctx = Get.context!;
    final r = await showDialog<bool>(
      context: ctx,
      builder: (c) => AlertDialog(
        title: Text(title),
        content: Text(message),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
          FilledButton(
            style: destructive ? FilledButton.styleFrom(backgroundColor: c.df.error, foregroundColor: c.cs.onError) : null,
            onPressed: () => Navigator.pop(c, true),
            child: Text(confirm),
          ),
        ],
      ),
    );
    return r ?? false;
  }
}

/// Monospace, selectable output block with optional copy button and truncation notice.
class DfCodeBlock extends StatelessWidget {
  const DfCodeBlock(this.text, {super.key, this.maxLines, this.copyLabel, this.truncatedNote});
  final String text;
  final int? maxLines;
  final String? copyLabel;
  final String? truncatedNote;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      decoration: BoxDecoration(color: context.df.surfaceMuted, borderRadius: BorderRadius.circular(DfTokens.rMedium)),
      padding: const EdgeInsets.all(10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (copyLabel != null)
            Align(
              alignment: Alignment.centerRight,
              child: IconButton(tooltip: 'Copy $copyLabel', icon: const Icon(Icons.copy_rounded, size: 20), onPressed: () => DfFeedback.copy(text, what: copyLabel!)),
            ),
          SelectableText(text.isEmpty ? '—' : text, maxLines: maxLines, style: AppTheme.mono(context)),
          if (truncatedNote != null) Padding(padding: const EdgeInsets.only(top: 8), child: Text(truncatedNote!, style: context.tt.bodySmall)),
        ],
      ),
    );
  }
}

/// Key/value row with copy (device info, results).
class DfKeyValue extends StatelessWidget {
  const DfKeyValue(this.label, this.value, {super.key, this.source, this.copyable = true, this.mono = false});
  final String label;
  final String value;
  final String? source; // e.g. "system", "unavailable"
  final bool copyable;
  final bool mono;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            flex: 4,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(label, style: context.tt.bodyMedium?.copyWith(color: context.df.textMuted)),
                if (source != null) Text(source!, style: context.tt.labelSmall?.copyWith(color: context.df.textMuted)),
              ],
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            flex: 6,
            child: SelectableText(value, style: mono ? AppTheme.mono(context, size: 13) : context.tt.bodyMedium?.copyWith(fontWeight: FontWeight.w600)),
          ),
          if (copyable)
            IconButton(
              tooltip: 'Copy $label',
              visualDensity: VisualDensity.compact,
              icon: Icon(Icons.copy_rounded, size: 18, color: context.df.textMuted),
              onPressed: () => DfFeedback.copy(value, what: label),
            ),
        ],
      ),
    );
  }
}

/// Copy / Share / Save / Reset actions under a result (KIT-S02 template).
class DfOutputActions extends StatelessWidget {
  const DfOutputActions({super.key, this.onCopy, this.onShare, this.onSave, this.onReset, this.extra = const []});
  final VoidCallback? onCopy;
  final VoidCallback? onShare;
  final VoidCallback? onSave;
  final VoidCallback? onReset;
  final List<Widget> extra;

  @override
  Widget build(BuildContext context) {
    return Wrap(
      spacing: 8,
      children: [
        if (onCopy != null) OutlinedButton.icon(onPressed: onCopy, icon: const Icon(Icons.copy_rounded, size: 18), label: const Text('Copy')),
        if (onShare != null) OutlinedButton.icon(onPressed: onShare, icon: const Icon(Icons.ios_share_rounded, size: 18), label: const Text('Share')),
        if (onSave != null) OutlinedButton.icon(onPressed: onSave, icon: const Icon(Icons.bookmark_add_outlined, size: 18), label: const Text('Save')),
        ...extra,
        if (onReset != null) TextButton.icon(onPressed: onReset, icon: const Icon(Icons.restart_alt_rounded, size: 18), label: const Text('Reset')),
      ],
    );
  }
}

/// Multi-line monospace input with paste and clear buttons.
class DfTextArea extends StatelessWidget {
  const DfTextArea({super.key, required this.controller, this.hint, this.minLines = 4, this.maxLines = 12, this.label, this.onChanged, this.errorText, this.mono = true, this.keyboardType});
  final TextEditingController controller;
  final String? hint;
  final String? label;
  final int minLines;
  final int maxLines;
  final ValueChanged<String>? onChanged;
  final String? errorText;
  final bool mono;
  final TextInputType? keyboardType;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            if (label != null) Expanded(child: Text(label!, style: context.tt.titleSmall)) else const Spacer(),
            IconButton(
              tooltip: 'Paste',
              visualDensity: VisualDensity.compact,
              icon: const Icon(Icons.content_paste_rounded, size: 20),
              onPressed: () async {
                final d = await Clipboard.getData(Clipboard.kTextPlain);
                if (d?.text != null) {
                  controller.text = d!.text!;
                  onChanged?.call(controller.text);
                }
              },
            ),
            IconButton(
              tooltip: 'Clear',
              visualDensity: VisualDensity.compact,
              icon: const Icon(Icons.clear_rounded, size: 20),
              onPressed: () {
                controller.clear();
                onChanged?.call('');
              },
            ),
          ],
        ),
        TextField(
          controller: controller,
          minLines: minLines,
          maxLines: maxLines,
          onChanged: onChanged,
          keyboardType: keyboardType ?? TextInputType.multiline,
          // Code and data must stay exactly as typed: no autocorrect and no curly quotes.
          autocorrect: !mono,
          enableSuggestions: !mono,
          smartQuotesType: mono ? SmartQuotesType.disabled : null,
          smartDashesType: mono ? SmartDashesType.disabled : null,
          style: mono ? AppTheme.mono(context) : null,
          decoration: InputDecoration(hintText: hint, errorText: errorText, errorMaxLines: 3),
        ),
      ],
    );
  }
}
