import 'dart:async';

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
import '../../../domain/dev_toolkit/hash_tools.dart';
import 'kit_widgets.dart';

/// KIT-08 file/text hash: SHA-256 default, SHA-512, and SHA-1/MD5 for legacy checks only. Files are
/// streamed in a background isolate with progress and Cancel; an expected hash can be compared.
/// Only the algorithm persists; the file is not retained.
class HashController extends GetxController {
  static const tool = 'hash';

  final text = TextEditingController();
  final expected = TextEditingController();
  final fileMode = true.obs;
  final algo = HashAlgo.sha256.obs;
  final filePath = RxnString();
  final fileLabel = RxnString();
  final running = false.obs;
  final progress = RxnDouble();
  final result = RxnString();
  final resultSource = ''.obs;
  final resultAlgo = HashAlgo.sha256.obs;
  final match = Rxn<HashMatch>();
  final error = RxnString();
  FileHashJob? _job;
  StreamSubscription<HashEvent>? _sub;

  @override
  void onInit() {
    super.onInit();
    KitPrefs.get<String>(tool, 'algo', HashAlgo.sha256.name).then((a) => algo.value = HashAlgo.values.firstWhere((e) => e.name == a, orElse: () => HashAlgo.sha256));
  }

  void setAlgo(HashAlgo a) {
    algo.value = a;
    KitPrefs.set(tool, 'algo', a.name);
    _clear();
  }

  void _clear() {
    result.value = null;
    match.value = null;
    error.value = null;
  }

  void loadExample() {
    fileMode.value = false;
    text.text = 'DevFriend';
    expected.text = '';
    _clear();
  }

  Future<void> pickFile() async {
    try {
      final f = await KitFiles.pick();
      if (f == null) return;
      if (f.path == null) {
        DfFeedback.toast('This file cannot be read from its location.', error: true);
        return;
      }
      filePath.value = f.path;
      fileLabel.value = '${f.name} (${Format.bytes(f.size)})';
      _clear();
    } catch (e) {
      Logger.logs('HashController.pickFile: $e');
      DfFeedback.toast('The file picker could not be opened.', error: true);
    }
  }

  void compareNow() {
    final r = result.value;
    if (r == null || expected.text.trim().isEmpty) {
      match.value = null;
      return;
    }
    match.value = HashTools.compare(r, expected.text, resultAlgo.value);
  }

  Future<void> run() async {
    _clear();
    final a = algo.value;
    if (!fileMode.value) {
      if (text.text.isEmpty) {
        error.value = 'Enter text to hash.';
        return;
      }
      result.value = HashTools.text(text.text, a);
      resultAlgo.value = a;
      resultSource.value = 'Text (UTF-8, ${text.text.length} characters)';
      compareNow();
      return;
    }
    final path = filePath.value;
    if (path == null) {
      error.value = 'Choose a file first.';
      return;
    }
    running.value = true;
    progress.value = 0;
    try {
      _job = await FileHashJob.start(path, a);
      _sub = _job!.events.listen((e) {
        switch (e) {
          case HashProgress(:final done, :final total):
            progress.value = total == 0 ? 1 : done / total;
          case HashDone(:final hex, :final bytes):
            result.value = hex;
            resultAlgo.value = a;
            resultSource.value = '${fileLabel.value ?? 'File'} · ${Format.bytes(bytes)} read';
            compareNow();
          case HashFailed(:final message):
            error.value = message;
        }
      }, onDone: () {
        if (running.value && result.value == null && error.value == null) error.value = 'Hashing was cancelled.';
        running.value = false;
        progress.value = null;
        _job = null;
      });
    } catch (e) {
      Logger.logs('HashController.run: $e');
      error.value = 'Hashing could not start.';
      running.value = false;
    }
  }

  void cancel() => _job?.cancel();

  void reset() {
    cancel();
    text.clear();
    expected.clear();
    filePath.value = null;
    fileLabel.value = null;
    _clear();
  }

  @override
  void onClose() {
    _job?.cancel();
    _sub?.cancel();
    text.dispose();
    expected.dispose();
    super.onClose();
  }
}

class HashBinding implements Bindings {
  @override
  void dependencies() => Get.lazyPut(HashController.new);
}

class HashView extends GetView<HashController> {
  const HashView({super.key});

  @override
  Widget build(BuildContext context) {
    final c = controller;
    return DfPage(
      title: 'File hash generator',
      toolId: 'kit.hash',
      bottom: DfPrimaryBar(children: [
        Obx(() => c.running.value ? OutlinedButton(onPressed: c.cancel, child: const Text('Cancel')) : OutlinedButton(onPressed: c.reset, child: const Text('Reset'))),
        Obx(() => FilledButton(onPressed: c.running.value ? null : c.run, child: const Text('Compute hash'))),
      ]),
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const KitIntro(icon: Icons.tag_rounded, text: 'Compute a checksum of a file or text and compare it with an expected value.'),
          DfCard(
            child: Obx(() => Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    KitField(
                      label: 'Algorithm',
                      child: KitChoice<HashAlgo>(values: HashAlgo.values, selected: c.algo.value, label: (a) => a.legacy ? '${a.label} (legacy)' : a.label, onSelected: c.setAlgo),
                    ),
                    if (c.algo.value.legacy) ...[
                      DfBanner('${c.algo.value.label} is broken for security use. Use it only to compare with a legacy published checksum.', tone: DfTone.warning),
                      const SizedBox(height: 12),
                    ],
                    KitField(label: 'Source', child: KitChoice<bool>(values: const [true, false], selected: c.fileMode.value, label: (v) => v ? 'File' : 'Text', onSelected: (v) => c.fileMode.value = v)),
                    if (c.fileMode.value)
                      DfTile(
                        title: c.fileLabel.value ?? 'No file chosen',
                        subtitle: 'Read in chunks in the background. The file is not kept.',
                        icon: Icons.insert_drive_file_rounded,
                        trailing: TextButton(onPressed: c.running.value ? null : c.pickFile, child: Text(c.fileLabel.value == null ? 'Choose' : 'Change')),
                      )
                    else
                      DfTextArea(controller: c.text, label: 'Text (hashed as UTF-8)', minLines: 2, maxLines: 8),
                    const SizedBox(height: 8),
                    KitField(
                      label: 'Expected hash (optional)',
                      help: 'Hex, any case; "sha256:…" and "hash  filename" forms are accepted.',
                      child: TextField(controller: c.expected, style: AppTheme.mono(context, size: 12), onChanged: (_) => c.compareNow()),
                    ),
                    KitExampleButton(onPressed: c.loadExample, label: 'Load text example'),
                  ],
                )),
          ),
          const SizedBox(height: 16),
          Obx(() {
            if (c.running.value) return KitProgress(label: 'Hashing', value: c.progress.value, onCancel: c.cancel);
            if (c.error.value != null) return KitError(c.error.value!);
            final r = c.result.value;
            if (r == null) return const KitResultPlaceholder();
            final m = c.match.value;
            return KitResultCard(
              title: c.resultAlgo.value.label,
              status: switch (m) {
                HashMatch.match => 'Match',
                HashMatch.mismatch => 'Mismatch',
                HashMatch.invalidExpected => 'Expected value invalid',
                null => 'Computed',
              },
              statusTone: switch (m) { HashMatch.match => DfTone.success, HashMatch.mismatch => DfTone.error, HashMatch.invalidExpected => DfTone.warning, null => DfTone.info },
              onCopy: () => DfFeedback.copy(r, what: 'Hash'),
              onShare: () => DfFeedback.shareText('${c.resultAlgo.value.label} $r'),
              onReset: c.reset,
              children: [
                Text(c.resultSource.value, style: context.tt.bodySmall),
                const SizedBox(height: 8),
                DfCodeBlock(r),
                if (m == HashMatch.match) const Padding(padding: EdgeInsets.only(top: 8), child: DfBanner('The hash matches the expected value.', tone: DfTone.success)),
                if (m == HashMatch.mismatch) const Padding(padding: EdgeInsets.only(top: 8), child: DfBanner('The hash does NOT match. The data differs from what the expected hash describes.', tone: DfTone.error)),
                if (m == HashMatch.invalidExpected)
                  Padding(padding: const EdgeInsets.only(top: 8), child: DfBanner('The expected value is not a ${c.resultAlgo.value.hexLength}-digit hex ${c.resultAlgo.value.label} hash.', tone: DfTone.warning)),
              ],
            );
          }),
        ],
      ),
    );
  }
}
