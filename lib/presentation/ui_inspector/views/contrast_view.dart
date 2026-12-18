import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../../routes/app_pages.dart';
import '../../../app/utils/custom_functions/logger.dart';
import '../../../app/config/tokens.dart';
import '../../../app/utils/custom_widgets/df_components.dart';
import '../../../app/utils/custom_widgets/df_io.dart';
import '../../../app/utils/custom_widgets/df_page.dart';
import '../../../data/repositories/ui_inspector/ui_store.dart';
import '../../../domain/ui_inspector/color_math.dart';
import 'common.dart';

/// UI-06 Contrast checker.
class ContrastController extends GetxController {
  final foreground = const Rgb(0x17, 0x23, 0x3A).obs;
  final background = const Rgb(255, 255, 255).obs;
  final loading = true.obs;

  ContrastResult get result => Wcag.evaluate(foreground.value, background.value);

  @override
  void onInit() {
    super.onInit();
    _init();
  }

  Future<void> _init() async {
    try {
      final args = Get.arguments;
      if (args is Map) {
        final fg = ColorMath.parse('${args['foreground'] ?? ''}');
        final bg = ColorMath.parse('${args['background'] ?? ''}');
        if (fg != null) foreground.value = fg;
        if (bg != null) background.value = bg;
      }
      await UiInspectorStore.to.ensureReady();
    } catch (e) {
      Logger.logs('Contrast init: $e');
    } finally {
      loading.value = false;
    }
  }

  void swap() {
    final f = foreground.value;
    foreground.value = background.value;
    background.value = f;
  }

  /// Opens the screenshot picker and uses the picked colour for [isForeground].
  Future<void> pickFromScreenshot({required bool isForeground}) async {
    try {
      final r = await Get.toNamed(PageNames.uiWorkspace, arguments: {'tool': 'picker', 'returnColor': true});
      if (r is String) {
        final c = ColorMath.parse(r);
        if (c != null) isForeground ? foreground.value = c : background.value = c;
      }
    } catch (e) {
      Logger.logs('pickFromScreenshot: $e');
      DfFeedback.toast('Could not open the screenshot picker', error: true);
    }
  }

  String report() {
    final r = result;
    String pf(bool b) => b ? 'Pass' : 'Fail';
    return [
      'Foreground ${foreground.value.hex} on background ${background.value.hex}',
      'Contrast ratio ${r.display}',
      'AA normal text (4.5:1): ${pf(r.aaNormal)}',
      'AA large text (3:1): ${pf(r.aaLarge)}',
      'AAA normal text (7:1): ${pf(r.aaaNormal)}',
      'AAA large text (4.5:1): ${pf(r.aaaLarge)}',
      'Non-text UI components (3:1): ${pf(r.nonText)}',
      'WCAG 2.x contrast only; not a full accessibility audit.',
    ].join('\n');
  }
}

class ContrastBinding implements Bindings {
  @override
  void dependencies() => Get.lazyPut(ContrastController.new);
}

class ContrastView extends GetView<ContrastController> {
  const ContrastView({super.key});

  @override
  Widget build(BuildContext context) {
    final store = UiInspectorStore.to;
    return DfPage(
      title: 'Contrast checker',
      toolId: 'ui.contrast',
      body: Obx(() {
        final fg = controller.foreground.value;
        final bg = controller.background.value;
        final r = controller.result;
        final recent = store.history.take(12).toList();
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            DfCard(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text('Colours', style: context.tt.titleMedium),
                  const SizedBox(height: 12),
                  ColorField(label: 'Foreground (text)', value: fg, onChanged: (c) => controller.foreground.value = c),
                  Wrap(spacing: 4, children: [
                    TextButton.icon(onPressed: () => controller.pickFromScreenshot(isForeground: true), icon: const Icon(Icons.colorize_rounded, size: 18), label: const Text('Pick from screenshot')),
                    if (store.lastColor.value.isNotEmpty)
                      TextButton(onPressed: () => controller.foreground.value = ColorMath.parse(store.lastColor.value)!, child: const Text('Use last picked')),
                  ]),
                  const SizedBox(height: 8),
                  ColorField(label: 'Background', value: bg, onChanged: (c) => controller.background.value = c),
                  Wrap(spacing: 4, children: [
                    TextButton.icon(onPressed: () => controller.pickFromScreenshot(isForeground: false), icon: const Icon(Icons.colorize_rounded, size: 18), label: const Text('Pick from screenshot')),
                    if (store.lastColor.value.isNotEmpty)
                      TextButton(onPressed: () => controller.background.value = ColorMath.parse(store.lastColor.value)!, child: const Text('Use last picked')),
                  ]),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: OutlinedButton.icon(onPressed: controller.swap, icon: const Icon(Icons.swap_vert_rounded), label: const Text('Swap colours')),
                  ),
                  if (recent.isNotEmpty) ...[
                    const SizedBox(height: 12),
                    Text('Recent colours: tap to use as foreground, long-press for background', style: context.tt.bodySmall?.copyWith(color: context.df.textMuted)),
                    const SizedBox(height: 8),
                    Wrap(spacing: 8, runSpacing: 8, children: [
                      for (final e in recent)
                        ColorSwatchBox(
                          color: e.rgb,
                          size: 40,
                          label: '${e.hex}: tap for foreground, long-press for background',
                          onTap: () => controller.foreground.value = e.rgb,
                          onLongPress: () => controller.background.value = e.rgb,
                        ),
                    ]),
                  ],
                ],
              ),
            ),
            const SizedBox(height: 16),
            DfCard(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Semantics(
                    label: 'Contrast ratio ${r.display}',
                    excludeSemantics: true,
                    child: Wrap(spacing: 8, crossAxisAlignment: WrapCrossAlignment.end, children: [
                      Text(r.display, style: context.tt.displaySmall?.copyWith(fontWeight: FontWeight.w800)),
                      Padding(
                        padding: const EdgeInsets.only(bottom: 6),
                        child: Text('contrast ratio', style: context.tt.bodyMedium?.copyWith(color: context.df.textMuted)),
                      ),
                    ]),
                  ),
                  const SizedBox(height: 4),
                  Text('Relative luminance: foreground ${Wcag.luminance(Wcag.composite(fg, bg.opaque)).toStringAsFixed(4)}, background ${Wcag.luminance(bg.opaque).toStringAsFixed(4)}',
                      style: context.tt.bodySmall?.copyWith(color: context.df.textMuted)),
                  if (fg.a < 255) Text('Foreground alpha is composited over the background before measuring.', style: context.tt.bodySmall?.copyWith(color: context.df.textMuted)),
                  const SizedBox(height: 12),
                  Wrap(spacing: 8, runSpacing: 8, children: [
                    _Check('AA normal text', '4.5:1', r.aaNormal),
                    _Check('AA large text', '3:1', r.aaLarge),
                    _Check('AAA normal text', '7:1', r.aaaNormal),
                    _Check('AAA large text', '4.5:1', r.aaaLarge),
                    _Check('Non-text UI', '3:1', r.nonText),
                  ]),
                  const SizedBox(height: 12),
                  Container(
                    padding: const EdgeInsets.all(16),
                    decoration: BoxDecoration(
                      color: Color(bg.opaque.argb),
                      borderRadius: BorderRadius.circular(DfTokens.rMedium),
                      border: Border.all(color: context.df.border),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('Large text sample (24 px)', style: TextStyle(color: Color(fg.argb), fontSize: 24, fontWeight: FontWeight.w600)),
                        const SizedBox(height: 6),
                        Text('Normal text sample (16 px). The quick brown fox jumps over the lazy dog.', style: TextStyle(color: Color(fg.argb), fontSize: 16)),
                        const SizedBox(height: 10),
                        Row(children: [
                          Icon(Icons.check_circle_rounded, color: Color(fg.argb)),
                          const SizedBox(width: 6),
                          Flexible(child: Text('Icon / UI component', style: TextStyle(color: Color(fg.argb)))),
                        ]),
                      ],
                    ),
                  ),
                  const SizedBox(height: 12),
                  DfOutputActions(onCopy: () => DfFeedback.copy(controller.report(), what: 'Contrast result')),
                ],
              ),
            ),
            const SizedBox(height: 12),
            const DfBanner(
              'Large text means at least 18 pt (24 px) regular or 14 pt (about 18.7 px) bold. Non-text contrast (3:1) applies to icons, borders and focus indicators. '
              'Sampling colours and checking contrast is one part of accessibility, not a full audit.',
              title: 'About these results',
            ),
          ],
        );
      }),
    );
  }
}

class _Check extends StatelessWidget {
  const _Check(this.label, this.threshold, this.pass);
  final String label;
  final String threshold;
  final bool pass;

  @override
  Widget build(BuildContext context) => InspectorChip(
        '$label ($threshold): ${pass ? 'Pass' : 'Fail'}',
        tone: pass ? DfTone.success : DfTone.error,
        icon: pass ? Icons.check_rounded : Icons.close_rounded,
      );
}
