import 'dart:convert';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../../app/utils/custom_functions/logger.dart';
import '../../../app/utils/custom_functions/format.dart';
import '../../../app/utils/custom_widgets/df_components.dart';
import '../../../app/utils/custom_widgets/df_io.dart';
import '../../../app/utils/custom_widgets/df_page.dart';
import '../../../data/repositories/dev_toolkit/kit_prefs.dart';
import '../../../domain/dev_toolkit/codec_tools.dart';
import 'kit_widgets.dart';

/// KIT-04 Base64 encoder/decoder: UTF-8 text and files, standard and URL-safe alphabets, explicit
/// padding handling and invalid-input errors. Only options persist (no input history).
class Base64Controller extends GetxController {
  static const tool = 'base64';
  static const maxFileBytes = 10 * 1000 * 1000;

  final input = TextEditingController();
  final encode = true.obs;
  final urlSafe = false.obs;
  final padding = true.obs; // encode: emit "="; decode: require "="
  final busy = false.obs;
  final error = RxnString();
  final errorDetail = RxnString();
  final outputText = RxnString();
  final outputBytes = Rxn<Uint8List>(); // decoded binary (not UTF-8)
  final fileName = RxnString(); // encode from file
  Uint8List? _fileBytes;

  @override
  void onInit() {
    super.onInit();
    _load();
  }

  Future<void> _load() async {
    encode.value = await KitPrefs.get<bool>(tool, 'encode', true);
    urlSafe.value = await KitPrefs.get<bool>(tool, 'urlSafe', false);
    padding.value = await KitPrefs.get<bool>(tool, 'padding', true);
  }

  void setEncode(bool v) {
    encode.value = v;
    KitPrefs.set(tool, 'encode', v);
    _clearOutput();
  }

  void setUrlSafe(bool v) {
    urlSafe.value = v;
    KitPrefs.set(tool, 'urlSafe', v);
  }

  void setPadding(bool v) {
    padding.value = v;
    KitPrefs.set(tool, 'padding', v);
  }

  void _clearOutput() {
    error.value = null;
    errorDetail.value = null;
    outputText.value = null;
    outputBytes.value = null;
  }

  void loadExample() {
    clearFile();
    input.text = encode.value ? 'Hello, DevFriend! Ünïcödé ✓' : 'SGVsbG8sIERldkZyaWVuZCEgw5xuw69jw7Zkw6kg4pyT';
    _clearOutput();
  }

  Future<void> pickFile() async {
    try {
      final f = await KitFiles.pick();
      if (f == null) return;
      final bytes = await KitFiles.readLimited(f, maxBytes: maxFileBytes);
      if (bytes == null) return;
      _fileBytes = bytes;
      fileName.value = '${f.name} (${Format.bytes(bytes.length)})';
      _clearOutput();
    } catch (e) {
      Logger.logs('Base64Controller.pickFile: $e');
      DfFeedback.toast('The file picker could not be opened.', error: true);
    }
  }

  void clearFile() {
    _fileBytes = null;
    fileName.value = null;
  }

  Future<void> run() async {
    _clearOutput();
    final safe = urlSafe.value;
    final pad = padding.value;
    try {
      if (encode.value) {
        final bytes = _fileBytes ?? (input.text.isEmpty ? null : Uint8List.fromList(utf8.encode(input.text)));
        if (bytes == null) {
          error.value = 'Enter text or choose a file to encode.';
          return;
        }
        busy.value = true;
        outputText.value = bytes.length > 256000 ? await Isolate.run(() => Base64Tools.encode(bytes, urlSafe: safe, padding: pad)) : Base64Tools.encode(bytes, urlSafe: safe, padding: pad);
      } else {
        final text = input.text;
        if (text.trim().isEmpty) {
          error.value = 'Paste Base64 text to decode.';
          return;
        }
        busy.value = true;
        final bytes = text.length > 256000 ? await Isolate.run(() => Base64Tools.decode(text, urlSafe: safe, requirePadding: pad)) : Base64Tools.decode(text, urlSafe: safe, requirePadding: pad);
        final utf = Base64Tools.tryUtf8(bytes);
        if (utf != null) {
          outputText.value = utf;
        } else {
          outputBytes.value = bytes;
        }
      }
    } on Base64Error catch (e) {
      error.value = e.toString();
      if (e.position != null) {
        final s = input.text;
        final from = (e.position! - 12).clamp(0, s.length);
        final to = (e.position! + 12).clamp(0, s.length);
        errorDetail.value = '…${s.substring(from, to)}…\n${' ' * (e.position! - from + 1)}^';
      }
    } catch (e) {
      Logger.logs('Base64Controller.run: $e');
      error.value = 'The conversion failed.';
    } finally {
      busy.value = false;
    }
  }

  void reset() {
    input.clear();
    clearFile();
    _clearOutput();
  }

  @override
  void onClose() {
    input.dispose();
    super.onClose();
  }
}

class Base64Binding implements Bindings {
  @override
  void dependencies() => Get.lazyPut(Base64Controller.new);
}

class Base64View extends GetView<Base64Controller> {
  const Base64View({super.key});

  @override
  Widget build(BuildContext context) {
    final c = controller;
    return DfPage(
      title: 'Base64 encoder/decoder',
      toolId: 'kit.base64',
      bottom: DfPrimaryBar(children: [
        OutlinedButton(onPressed: c.reset, child: const Text('Reset')),
        Obx(() => FilledButton(onPressed: c.busy.value ? null : c.run, child: Text(c.encode.value ? 'Encode' : 'Decode'))),
      ]),
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const KitIntro(icon: Icons.code_rounded, text: 'Encode or decode UTF-8 text and files. Standard (RFC 4648 §4) and URL-safe (§5) alphabets.'),
          const DfBanner('Base64 is an encoding, not encryption: anyone can decode it.', tone: DfTone.info),
          const SizedBox(height: 12),
          DfCard(
            child: Obx(() => Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    KitField(label: 'Mode', child: KitChoice<bool>(values: const [true, false], selected: c.encode.value, label: (v) => v ? 'Encode' : 'Decode', onSelected: c.setEncode)),
                    KitField(
                      label: 'Alphabet',
                      child: KitChoice<bool>(values: const [false, true], selected: c.urlSafe.value, label: (v) => v ? 'URL-safe (- _)' : 'Standard (+ /)', onSelected: c.setUrlSafe),
                    ),
                    KitSwitch(
                      title: c.encode.value ? 'Add padding (=)' : 'Require padding (=)',
                      subtitle: c.encode.value ? 'Turn off for JWT-style unpadded output.' : 'Off accepts unpadded input such as JWT parts.',
                      value: c.padding.value,
                      onChanged: c.setPadding,
                    ),
                    if (c.fileName.value != null)
                      DfTile(
                        title: 'File: ${c.fileName.value}',
                        subtitle: 'The file is encoded instead of the text box.',
                        icon: Icons.insert_drive_file_rounded,
                        trailing: IconButton(tooltip: 'Remove file', icon: const Icon(Icons.close_rounded), onPressed: c.clearFile),
                      )
                    else
                      DfTextArea(controller: c.input, label: c.encode.value ? 'Text (UTF-8)' : 'Base64 input', minLines: 4, maxLines: 12),
                    Wrap(spacing: 8, children: [
                      KitExampleButton(onPressed: c.loadExample),
                      if (c.encode.value) TextButton.icon(onPressed: c.pickFile, icon: const Icon(Icons.attach_file_rounded, size: 18), label: const Text('Encode a file')),
                    ]),
                  ],
                )),
          ),
          const SizedBox(height: 16),
          Obx(() {
            if (c.error.value != null) return KitError(c.error.value!, title: c.encode.value ? null : 'Invalid Base64', detail: c.errorDetail.value);
            final text = c.outputText.value;
            final bytes = c.outputBytes.value;
            if (text == null && bytes == null) return const KitResultPlaceholder();
            if (bytes != null) {
              return KitResultCard(
                title: 'Decoded binary data',
                status: Format.bytes(bytes.length),
                statusTone: DfTone.info,
                onSave: () => KitFiles.saveCopy(bytes, 'devfriend-decoded.bin', mime: 'application/octet-stream'),
                onShare: () => DfFeedback.shareBytes(bytes, 'devfriend-decoded.bin'),
                onReset: c.reset,
                children: [
                  const Text('The decoded bytes are not UTF-8 text, so they are shown as hex. Save them as a file to use them.'),
                  const SizedBox(height: 8),
                  DfCodeBlock(Base64Tools.hexPreview(bytes, max: 256)),
                ],
              );
            }
            return KitResultCard(
              title: c.encode.value ? 'Base64' : 'Decoded text (UTF-8)',
              status: '${text!.length} characters',
              onCopy: () => DfFeedback.copy(text, what: 'Result'),
              onShare: () => DfFeedback.shareText(text),
              onSave: () => KitFiles.saveCopy(Uint8List.fromList(utf8.encode(text)), c.encode.value ? 'devfriend-base64.txt' : 'devfriend-decoded.txt', mime: 'text/plain'),
              onReset: c.reset,
              children: [KitOutputText(text)],
            );
          }),
        ],
      ),
    );
  }
}
