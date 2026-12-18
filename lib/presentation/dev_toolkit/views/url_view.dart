import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../../app/utils/custom_widgets/df_components.dart';
import '../../../app/utils/custom_widgets/df_io.dart';
import '../../../app/utils/custom_widgets/df_page.dart';
import '../../../data/repositories/dev_toolkit/kit_prefs.dart';
import '../../../domain/dev_toolkit/codec_tools.dart';
import 'kit_widgets.dart';

/// KIT-05 URL encode/decode with an explicit component vs full-URL mode. Only the mode persists.
class UrlToolController extends GetxController {
  static const tool = 'url';

  final input = TextEditingController();
  final mode = UrlMode.encodeComponent.obs;
  final plus = false.obs; // form encoding: space <-> +
  final output = RxnString();
  final error = RxnString();
  final parts = Rxn<List<(String, String)>>();

  @override
  void onInit() {
    super.onInit();
    KitPrefs.get<String>(tool, 'mode', UrlMode.encodeComponent.name).then((m) => mode.value = UrlMode.values.firstWhere((e) => e.name == m, orElse: () => UrlMode.encodeComponent));
    KitPrefs.get<bool>(tool, 'plus', false).then((v) => plus.value = v);
  }

  void setMode(UrlMode m) {
    mode.value = m;
    KitPrefs.set(tool, 'mode', m.name);
    _clear();
  }

  void setPlus(bool v) {
    plus.value = v;
    KitPrefs.set(tool, 'plus', v);
  }

  void _clear() {
    output.value = null;
    error.value = null;
    parts.value = null;
  }

  void loadExample() {
    input.text = switch (mode.value) {
      UrlMode.encodeComponent => 'name=Dev Friend & mode=test/ü',
      UrlMode.decodeComponent => 'name%3DDev%20Friend%20%26%20mode%3Dtest%2F%C3%BC',
      UrlMode.encodeFull => 'https://api.example.test/search?q=café latte&page=2#résumé',
      UrlMode.decodeFull => 'https://api.example.test/search?q=caf%C3%A9%20latte&path=a%2Fb&page=2',
    };
    _clear();
  }

  void run() {
    _clear();
    if (input.text.isEmpty) {
      error.value = 'Enter text or a URL first.';
      return;
    }
    try {
      final out = UrlTools.run(mode.value, input.text, spaceAsPlus: plus.value);
      output.value = out;
      if (mode.value.full) parts.value = UrlTools.parts(mode.value.encode ? out : input.text);
    } on UrlError catch (e) {
      error.value = e.toString();
    }
  }

  void reset() {
    input.clear();
    _clear();
  }

  @override
  void onClose() {
    input.dispose();
    super.onClose();
  }
}

class UrlToolBinding implements Bindings {
  @override
  void dependencies() => Get.lazyPut(UrlToolController.new);
}

class UrlToolView extends GetView<UrlToolController> {
  const UrlToolView({super.key});

  @override
  Widget build(BuildContext context) {
    final c = controller;
    return DfPage(
      title: 'URL encode/decode',
      toolId: 'kit.url',
      bottom: DfPrimaryBar(children: [
        OutlinedButton(onPressed: c.reset, child: const Text('Reset')),
        FilledButton(onPressed: c.run, child: const Text('Convert')),
      ]),
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const KitIntro(icon: Icons.link_rounded, text: 'Percent-encode (RFC 3986) a single component such as a query value, or a full URL while keeping its structure.'),
          DfCard(
            child: Obx(() => Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    KitField(
                      label: 'Mode',
                      help: c.mode.value.full
                          ? 'Full URL: delimiters such as / ? & = # stay as they are.'
                          : 'Component: every character except A-Z a-z 0-9 - . _ ~ is encoded, including / ? & =.',
                      child: KitChoice<UrlMode>(values: UrlMode.values, selected: c.mode.value, label: (m) => m.label, onSelected: c.setMode),
                    ),
                    if (!c.mode.value.full)
                      KitSwitch(title: 'Form encoding (space as +)', subtitle: 'application/x-www-form-urlencoded', value: c.plus.value, onChanged: c.setPlus),
                    DfTextArea(controller: c.input, label: c.mode.value.full ? 'URL' : 'Text', minLines: 3, maxLines: 10),
                    KitExampleButton(onPressed: c.loadExample),
                  ],
                )),
          ),
          const SizedBox(height: 16),
          Obx(() {
            if (c.error.value != null) return KitError(c.error.value!);
            final out = c.output.value;
            if (out == null) return const KitResultPlaceholder();
            final p = c.parts.value;
            return KitResultCard(
              status: out == c.input.text ? 'Unchanged' : 'Converted',
              statusTone: out == c.input.text ? DfTone.neutral : DfTone.success,
              onCopy: () => DfFeedback.copy(out, what: 'Result'),
              onShare: () => DfFeedback.shareText(out),
              onReset: c.reset,
              children: [
                KitOutputText(out),
                if (p != null) ...[
                  const SizedBox(height: 12),
                  Text('URL parts (decoded)', style: Theme.of(context).textTheme.titleSmall),
                  for (final (k, v) in p) DfKeyValue(k, v, mono: true),
                ],
              ],
            );
          }),
        ],
      ),
    );
  }
}
