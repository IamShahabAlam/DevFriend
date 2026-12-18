import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../../app/utils/custom_functions/ids.dart';
import '../../../app/utils/custom_widgets/df_components.dart';
import '../../../app/utils/custom_widgets/df_io.dart';
import '../../../app/utils/custom_widgets/df_page.dart';
import '../../../data/repositories/dev_toolkit/kit_prefs.dart';
import 'kit_widgets.dart';

/// KIT-07 UUID generator: RFC 4122 version 4 from `Random.secure()` (via [Ids.uuid]), 1–1000 at a time.
/// The batch count and formatting options persist.
class UuidController extends GetxController {
  static const tool = 'uuid';
  static const maxCount = 1000;

  final count = TextEditingController(text: '1');
  final uppercase = false.obs;
  final hyphens = true.obs;
  final countError = RxnString();
  final uuids = <String>[].obs;

  @override
  void onInit() {
    super.onInit();
    KitPrefs.get<int>(tool, 'count', 1).then((v) => count.text = '$v');
    KitPrefs.get<bool>(tool, 'uppercase', false).then((v) => uppercase.value = v);
    KitPrefs.get<bool>(tool, 'hyphens', true).then((v) => hyphens.value = v);
  }

  String _fmt(String u) {
    var s = hyphens.value ? u : u.replaceAll('-', '');
    if (uppercase.value) s = s.toUpperCase();
    return s;
  }

  void setUppercase(bool v) {
    uppercase.value = v;
    KitPrefs.set(tool, 'uppercase', v);
  }

  void setHyphens(bool v) {
    hyphens.value = v;
    KitPrefs.set(tool, 'hyphens', v);
  }

  void generate() {
    final n = int.tryParse(count.text.trim());
    if (n == null || n < 1 || n > maxCount) {
      countError.value = 'Enter a whole number from 1 to $maxCount.';
      return;
    }
    countError.value = null;
    KitPrefs.set(tool, 'count', n);
    uuids.assignAll(List.generate(n, (_) => Ids.uuid()));
  }

  String get text => uuids.map(_fmt).join('\n');

  void reset() {
    uuids.clear();
    countError.value = null;
  }

  @override
  void onClose() {
    count.dispose();
    super.onClose();
  }
}

class UuidBinding implements Bindings {
  @override
  void dependencies() => Get.lazyPut(UuidController.new);
}

class UuidView extends GetView<UuidController> {
  const UuidView({super.key});

  @override
  Widget build(BuildContext context) {
    final c = controller;
    return DfPage(
      title: 'UUID generator',
      toolId: 'kit.uuid',
      bottom: DfPrimaryBar(children: [
        OutlinedButton(onPressed: c.reset, child: const Text('Reset')),
        FilledButton(onPressed: c.generate, child: const Text('Generate UUIDs')),
      ]),
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const KitIntro(icon: Icons.fingerprint_rounded, text: 'Random UUID version 4 (RFC 4122) from the system\'s cryptographically secure random source.'),
          DfCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Obx(() => KitField(
                      label: 'How many',
                      child: TextField(
                        controller: c.count,
                        keyboardType: TextInputType.number,
                        decoration: InputDecoration(hintText: '1–${UuidController.maxCount}', errorText: c.countError.value),
                        onSubmitted: (_) => c.generate(),
                      ),
                    )),
                Wrap(spacing: 8, children: [
                  for (final n in const [1, 10, 100])
                    ActionChip(
                      label: Text('$n'),
                      onPressed: () {
                        c.count.text = '$n';
                        c.generate();
                      },
                    ),
                ]),
                Obx(() => KitSwitch(title: 'Uppercase', value: c.uppercase.value, onChanged: c.setUppercase)),
                Obx(() => KitSwitch(title: 'Hyphens', subtitle: 'Off gives 32 hex digits.', value: c.hyphens.value, onChanged: c.setHyphens)),
              ],
            ),
          ),
          const SizedBox(height: 16),
          Obx(() {
            if (c.uuids.isEmpty) return const KitResultPlaceholder(message: 'Choose how many and tap Generate UUIDs.');
            final text = c.text;
            return KitResultCard(
              title: c.uuids.length == 1 ? 'UUID v4' : '${c.uuids.length} UUIDs v4',
              status: 'Secure random',
              onCopy: () => DfFeedback.copy(text, what: c.uuids.length == 1 ? 'UUID' : 'UUIDs'),
              onShare: () => DfFeedback.shareText(text),
              onSave: () => KitFiles.saveCopy(Uint8List.fromList(utf8.encode('$text\n')), 'devfriend-uuids.txt', mime: 'text/plain'),
              onReset: c.reset,
              children: [KitOutputText(text)],
            );
          }),
        ],
      ),
    );
  }
}
