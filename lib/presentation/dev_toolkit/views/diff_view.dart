import 'dart:convert';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../../app/utils/custom_functions/logger.dart';
import '../../../app/config/app_theme.dart';
import '../../../app/config/tokens.dart';
import '../../../app/utils/custom_functions/format.dart';
import '../../../app/utils/custom_widgets/df_components.dart';
import '../../../app/utils/custom_widgets/df_io.dart';
import '../../../app/utils/custom_widgets/df_page.dart';
import '../../../data/repositories/dev_toolkit/kit_prefs.dart';
import '../../../domain/dev_toolkit/diff_tools.dart';
import '../../../domain/dev_toolkit/hash_tools.dart';
import 'kit_widgets.dart';

/// KIT-11 text & file comparison: unified and side-by-side line diff, whitespace toggle, and a hash
/// comparison for binary files (never diffed as text). Sources stay in memory.
class DiffController extends GetxController {
  static const tool = 'diff';
  static const maxFileBytes = 5 * 1000 * 1000;

  final original = TextEditingController();
  final modified = TextEditingController();
  final ignoreWhitespace = false.obs;
  final sideBySide = false.obs;
  final busy = false.obs;
  final result = Rxn<DiffResult>();
  final error = RxnString();
  final binary = Rxn<({String nameA, String nameB, String hashA, String hashB, int sizeA, int sizeB})>();
  final fileA = RxnString();
  final fileB = RxnString();
  Uint8List? _bytesA, _bytesB;

  @override
  void onInit() {
    super.onInit();
    KitPrefs.get<bool>(tool, 'ignoreWhitespace', false).then((v) => ignoreWhitespace.value = v);
    KitPrefs.get<bool>(tool, 'sideBySide', false).then((v) => sideBySide.value = v);
  }

  void setIgnoreWhitespace(bool v) {
    ignoreWhitespace.value = v;
    KitPrefs.set(tool, 'ignoreWhitespace', v);
    if (result.value != null) run();
  }

  void setSideBySide(bool v) {
    sideBySide.value = v;
    KitPrefs.set(tool, 'sideBySide', v);
  }

  void loadExample() {
    _clearFiles();
    original.text = 'version: 1\nname: DevFriend\nstatus: draft\nowner: ada@example.test\nretries: 3';
    modified.text = 'version: 2\nname: DevFriend\nstatus: ready\nowner:   ada@example.test\nretries: 3\ntimeout: 30';
    _clear();
  }

  void _clear() {
    result.value = null;
    error.value = null;
    binary.value = null;
  }

  void _clearFiles() {
    _bytesA = null;
    _bytesB = null;
    fileA.value = null;
    fileB.value = null;
  }

  Future<void> pick(bool first) async {
    try {
      final f = await KitFiles.pick();
      if (f == null) return;
      final bytes = await KitFiles.readLimited(f, maxBytes: maxFileBytes);
      if (bytes == null) return;
      final label = '${f.name} (${Format.bytes(bytes.length)})';
      if (first) {
        _bytesA = bytes;
        fileA.value = label;
      } else {
        _bytesB = bytes;
        fileB.value = label;
      }
      if (!DiffTools.looksBinary(bytes)) (first ? original : modified).text = utf8.decode(bytes);
      _clear();
    } catch (e) {
      Logger.logs('DiffController.pick: $e');
      DfFeedback.toast('The file could not be opened.', error: true);
    }
  }

  void clearFile(bool first) {
    if (first) {
      _bytesA = null;
      fileA.value = null;
    } else {
      _bytesB = null;
      fileB.value = null;
    }
  }

  Future<void> run() async {
    _clear();
    final a = _bytesA, b = _bytesB;
    if ((a != null && DiffTools.looksBinary(a)) || (b != null && DiffTools.looksBinary(b))) {
      if (a == null || b == null) {
        error.value = 'A binary file cannot be compared with text. Choose two files to compare their SHA-256 hashes.';
        return;
      }
      busy.value = true;
      try {
        final (ha, hb) = await Isolate.run(() => (HashTools.bytes(a, HashAlgo.sha256), HashTools.bytes(b, HashAlgo.sha256)));
        binary.value = (nameA: fileA.value!, nameB: fileB.value!, hashA: ha, hashB: hb, sizeA: a.length, sizeB: b.length);
      } catch (e) {
        Logger.logs('DiffController.run (binary): $e');
        error.value = 'The files could not be hashed.';
      } finally {
        busy.value = false;
      }
      return;
    }
    final x = original.text, y = modified.text;
    if (x.isEmpty && y.isEmpty) {
      error.value = 'Enter or open the two texts to compare.';
      return;
    }
    busy.value = true;
    final ws = ignoreWhitespace.value;
    try {
      result.value = x.length + y.length > 100000 ? await Isolate.run(() => DiffTools.diff(x, y, ignoreWhitespace: ws)) : DiffTools.diff(x, y, ignoreWhitespace: ws);
    } on DiffTooLarge catch (e) {
      error.value = e.message;
    } catch (e) {
      Logger.logs('DiffController.run: $e');
      error.value = 'The comparison failed.';
    } finally {
      busy.value = false;
    }
  }

  void swap() {
    final t = original.text;
    original.text = modified.text;
    modified.text = t;
    final (ba, fa) = (_bytesA, fileA.value);
    _bytesA = _bytesB;
    fileA.value = fileB.value;
    _bytesB = ba;
    fileB.value = fa;
    _clear();
  }

  void reset() {
    original.clear();
    modified.clear();
    _clearFiles();
    _clear();
  }

  String unifiedText() => DiffTools.unified(result.value!, oldName: fileA.value ?? 'original', newName: fileB.value ?? 'modified');

  @override
  void onClose() {
    original.dispose();
    modified.dispose();
    super.onClose();
  }
}

class DiffBinding implements Bindings {
  @override
  void dependencies() => Get.lazyPut(DiffController.new);
}

class DiffView extends GetView<DiffController> {
  const DiffView({super.key});

  @override
  Widget build(BuildContext context) {
    final c = controller;
    Widget fileRow(bool first) => Obx(() {
          final name = first ? c.fileA.value : c.fileB.value;
          return Wrap(crossAxisAlignment: WrapCrossAlignment.center, spacing: 8, children: [
            TextButton.icon(onPressed: () => c.pick(first), icon: const Icon(Icons.attach_file_rounded, size: 18), label: Text(name == null ? 'Open file' : 'Change file')),
            if (name != null) ...[
              Text(name, style: context.tt.bodySmall),
              IconButton(tooltip: 'Remove file', icon: const Icon(Icons.close_rounded, size: 18), onPressed: () => c.clearFile(first)),
            ],
          ]);
        });
    return DfPage(
      title: 'Text & file comparison',
      toolId: 'kit.diff',
      bottom: DfPrimaryBar(children: [
        OutlinedButton(onPressed: c.reset, child: const Text('Reset')),
        Obx(() => FilledButton(onPressed: c.busy.value ? null : c.run, child: Text(c.busy.value ? 'Comparing…' : 'Compare'))),
      ]),
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const KitIntro(icon: Icons.difference_rounded, text: 'Line-by-line comparison. Binary files are compared by SHA-256 hash, never as text.'),
          DfCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                DfTextArea(controller: c.original, label: 'Original', minLines: 4, maxLines: 10),
                fileRow(true),
                DfTextArea(controller: c.modified, label: 'Modified', minLines: 4, maxLines: 10),
                fileRow(false),
                Obx(() => KitSwitch(title: 'Ignore whitespace', subtitle: 'Leading/trailing spaces and runs of spaces are treated as equal.', value: c.ignoreWhitespace.value, onChanged: c.setIgnoreWhitespace)),
                Wrap(spacing: 8, children: [
                  KitExampleButton(onPressed: c.loadExample),
                  TextButton.icon(onPressed: c.swap, icon: const Icon(Icons.swap_vert_rounded, size: 18), label: const Text('Swap sides')),
                ]),
              ],
            ),
          ),
          const SizedBox(height: 16),
          Obx(() {
            if (c.busy.value) return const KitProgress(label: 'Comparing…');
            if (c.error.value != null) return KitError(c.error.value!);
            final bin = c.binary.value;
            if (bin != null) {
              final same = bin.hashA == bin.hashB;
              return KitResultCard(
                title: same ? 'Files are identical' : 'Files differ',
                status: 'Binary · SHA-256',
                statusTone: same ? DfTone.success : DfTone.warning,
                onReset: c.reset,
                children: [
                  DfKeyValue(bin.nameA, bin.hashA, mono: true),
                  DfKeyValue(bin.nameB, bin.hashB, mono: true),
                  Text(same ? 'The SHA-256 hashes match, so the contents are byte-for-byte identical.' : 'The SHA-256 hashes differ, so the contents are not identical. Binary data is not compared line by line.'),
                ],
              );
            }
            final r = c.result.value;
            if (r == null) return const KitResultPlaceholder();
            final unified = c.unifiedText();
            return KitResultCard(
              title: r.identical ? 'No differences' : '+${r.added} added · −${r.removed} removed',
              status: '${r.unchanged} unchanged',
              statusTone: r.identical ? DfTone.success : DfTone.info,
              onCopy: r.identical ? null : () => DfFeedback.copy(unified, what: 'Diff'),
              onShare: r.identical ? null : () => DfFeedback.shareText(unified),
              onSave: r.identical ? null : () => KitFiles.saveCopy(Uint8List.fromList(utf8.encode(unified)), 'devfriend.diff', mime: 'text/x-diff'),
              onReset: c.reset,
              children: [
                if (r.identical && c.ignoreWhitespace.value) const Text('Identical when whitespace is ignored.'),
                if (!r.identical) ...[
                  KitChoice<bool>(values: const [false, true], selected: c.sideBySide.value, label: (v) => v ? 'Side by side' : 'Unified', onSelected: c.setSideBySide),
                  const SizedBox(height: 12),
                  _DiffLines(result: r, sideBySide: c.sideBySide.value),
                ],
              ],
            );
          }),
        ],
      ),
    );
  }
}

class _DiffLines extends StatelessWidget {
  const _DiffLines({required this.result, required this.sideBySide});
  final DiffResult result;
  final bool sideBySide;

  static const maxRows = 2000;

  @override
  Widget build(BuildContext context) {
    final mono = AppTheme.mono(context, size: 12);
    final df = context.df;
    Color? bg(DiffOp op) => switch (op) { DiffOp.insert => df.successBg, DiffOp.delete => df.errorBg, DiffOp.equal => null };
    String sign(DiffOp op) => switch (op) { DiffOp.insert => '+', DiffOp.delete => '−', DiffOp.equal => ' ' };
    final lines = result.lines.take(maxRows).toList();
    final children = <Widget>[];
    if (!sideBySide) {
      for (final l in lines) {
        children.add(Container(
          color: bg(l.op),
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
          child: Text('${sign(l.op)} ${(l.oldNo ?? l.newNo).toString().padLeft(4)}  ${l.text}', style: mono.copyWith(color: l.op == DiffOp.equal ? df.text : (l.op == DiffOp.insert ? df.success : df.error))),
        ));
      }
    } else {
      // Pair deletions with following insertions on the same row.
      var i = 0;
      while (i < lines.length) {
        final l = lines[i];
        if (l.op == DiffOp.equal) {
          children.add(_pair(context, l, l, mono));
          i++;
          continue;
        }
        final dels = <DiffLine>[], ins = <DiffLine>[];
        while (i < lines.length && lines[i].op == DiffOp.delete) {
          dels.add(lines[i++]);
        }
        while (i < lines.length && lines[i].op == DiffOp.insert) {
          ins.add(lines[i++]);
        }
        for (var k = 0; k < (dels.length > ins.length ? dels.length : ins.length); k++) {
          children.add(_pair(context, k < dels.length ? dels[k] : null, k < ins.length ? ins[k] : null, mono));
        }
      }
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text('Legend: + added (green), − removed (red)', style: context.tt.bodySmall),
        const SizedBox(height: 6),
        Container(
          decoration: BoxDecoration(border: Border.all(color: df.border), borderRadius: BorderRadius.circular(DfTokens.rSmall)),
          clipBehavior: Clip.antiAlias,
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: children),
        ),
        if (result.lines.length > maxRows) Padding(padding: const EdgeInsets.only(top: 8), child: Text('Showing the first $maxRows lines. Copy/Share/Save include the full diff.', style: context.tt.bodySmall)),
      ],
    );
  }

  Widget _pair(BuildContext context, DiffLine? left, DiffLine? right, TextStyle mono) {
    final df = context.df;
    Widget cell(DiffLine? l, bool isLeft) {
      final changed = l != null && l.op != DiffOp.equal;
      return Expanded(
        child: Container(
          color: changed ? (isLeft ? df.errorBg : df.successBg) : null,
          padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
          child: Text(l == null ? '' : '${(isLeft ? l.oldNo : l.newNo) ?? ''} ${changed ? (isLeft ? '−' : '+') : ' '} ${l.text}',
              style: mono.copyWith(color: changed ? (isLeft ? df.error : df.success) : df.text)),
        ),
      );
    }

    return IntrinsicHeight(child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [cell(left, true), VerticalDivider(width: 1, color: df.border), cell(right, false)]));
  }
}
