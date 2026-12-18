import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../../routes/app_pages.dart';
import '../../../app/utils/custom_functions/logger.dart';
import '../../../app/config/tokens.dart';
import '../../../app/utils/custom_widgets/df_components.dart';
import '../../../app/utils/custom_widgets/df_io.dart';
import '../../../app/utils/custom_widgets/df_local.dart';
import '../../../app/utils/custom_widgets/df_page.dart';
import '../../../data/repositories/ui_inspector/ui_store.dart';
import '../../../data/services/ui_inspector/inspector_session.dart';
import '../../../domain/ui_inspector/color_math.dart';
import 'common.dart';

/// UI-S04 Colour history & palettes.
class ColorsController extends GetxController {
  final store = UiInspectorStore.to;
  final loading = true.obs;
  final error = RxnString();

  @override
  void onInit() {
    super.onInit();
    load();
  }

  Future<void> load() async {
    loading.value = true;
    error.value = null;
    try {
      await store.ensureReady();
      // Merge anything picked in the floating toolbox while we were away.
      if (Get.isRegistered<InspectorSessionController>()) await InspectorSessionController.to.drainColors();
    } catch (e) {
      Logger.logs('Colors load: $e');
      error.value = 'Saved colours could not be opened.';
    } finally {
      loading.value = false;
    }
  }

  Rgb? get current => ColorMath.parse(store.lastColor.value);

  Future<void> select(Rgb c) async {
    try {
      await store.addColor(c, source: 'manual');
    } catch (e) {
      Logger.logs('select colour: $e');
      DfFeedback.toast('Could not save the colour', error: true);
    }
  }

  Future<void> clearHistory() async {
    final ok = await DfFeedback.confirm('Clear colour history?', 'Recent colours are removed. The last picked colour and saved palette are kept.', confirm: 'Clear', destructive: true);
    if (!ok) return;
    await store.clearHistory();
    DfFeedback.toast('Colour history cleared');
  }

  Future<void> deleteHistory(ColorEntry e) async {
    await store.deleteColor(e.id);
    DfFeedback.toast('${e.hex} removed from history');
  }

  Future<void> saveNamed(BuildContext context, Rgb c) => saveColorToPalette(context, c);

  Future<void> deleteSaved(SavedColor s) async {
    final ok = await DfFeedback.confirm('Delete "${s.name}"?', 'The colour ${s.hex} is removed from ${s.palette}.', confirm: 'Delete', destructive: true);
    if (!ok) return;
    await store.deletePaletteColor(s.id);
  }
}

class ColorsBinding implements Bindings {
  @override
  void dependencies() => Get.lazyPut(ColorsController.new);
}

class ColorsView extends GetView<ColorsController> {
  const ColorsView({super.key});

  @override
  Widget build(BuildContext context) {
    final store = UiInspectorStore.to;
    return DfPage(
      title: 'Colors & palettes',
      toolId: 'ui.colors',
      body: Obx(() {
        if (controller.loading.value) return const Padding(padding: EdgeInsets.all(32), child: Center(child: CircularProgressIndicator()));
        if (controller.error.value != null) {
          return DfEmptyState(icon: Icons.error_outline_rounded, title: 'Colours unavailable', message: controller.error.value!, action: 'Retry', onAction: controller.load);
        }
        final current = controller.current;
        final history = store.history.toList();
        final palette = store.palette.toList();
        final groups = <String, List<SavedColor>>{};
        for (final s in palette) {
          groups.putIfAbsent(s.palette, () => []).add(s);
        }
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (current == null)
              const DfEmptyState(icon: Icons.palette_outlined, title: 'No colour picked yet', message: 'Pick a colour from a screenshot or the floating toolbox, or enter one below.')
            else
              ColorValueCard(
                color: current,
                title: 'Last picked colour',
                caption: 'Values are the sampled sRGB pixel. Display and capture scaling or colour management can differ from a design token.',
                actions: [
                  OutlinedButton.icon(onPressed: () => controller.saveNamed(context, current), icon: const Icon(Icons.bookmark_add_outlined, size: 18), label: const Text('Save to palette')),
                  OutlinedButton.icon(
                    onPressed: () => Get.toNamed(PageNames.uiContrast, arguments: {'foreground': current.hex}),
                    icon: const Icon(Icons.contrast_rounded, size: 18),
                    label: const Text('Check contrast'),
                  ),
                ],
              ),
            const SizedBox(height: 12),
            DfCard(
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                Text('Add a colour', style: context.tt.titleSmall),
                const SizedBox(height: 8),
                _AddColor(onAdd: controller.select),
                const SizedBox(height: 8),
                OutlinedButton.icon(
                  onPressed: () => Get.toNamed(PageNames.uiWorkspace, arguments: 'picker'),
                  icon: const Icon(Icons.colorize_rounded),
                  label: const Text('Pick from a screenshot'),
                ),
              ]),
            ),
            DfSectionHeader('Recent colours (${history.length}/${UiInspectorStore.maxHistory})', action: history.isEmpty ? null : 'Clear', onAction: history.isEmpty ? null : controller.clearHistory),
            if (history.isEmpty)
              Text('No recent colours. Picked colours appear here (up to 50 unique values).', style: context.tt.bodyMedium?.copyWith(color: context.df.textMuted))
            else ...[
              Text('Tap to make current; long-press to remove.', style: context.tt.bodySmall?.copyWith(color: context.df.textMuted)),
              const SizedBox(height: 8),
              Wrap(spacing: 8, runSpacing: 8, children: [
                for (final e in history)
                  ColorSwatchBox(
                    color: e.rgb,
                    size: 48,
                    selected: e.hex == store.lastColor.value,
                    label: '${e.hex}, picked ${e.source}',
                    onTap: () => controller.select(e.rgb),
                    onLongPress: () => controller.deleteHistory(e),
                  ),
              ]),
            ],
            const DfSectionHeader('Saved palette'),
            if (palette.isEmpty)
              Text('No saved colours. Use "Save to palette" to name and keep a colour.', style: context.tt.bodyMedium?.copyWith(color: context.df.textMuted))
            else
              for (final g in groups.entries) ...[
                Padding(padding: const EdgeInsets.only(bottom: 6, top: 4), child: Text(g.key, style: context.tt.titleSmall)),
                DfListGroup(children: [
                  for (final s in g.value)
                    DfTile(
                      title: s.name,
                      subtitle: '${s.hex} · ${ColorMath.parse(s.hex)!.rgbString}',
                      leading: ColorSwatchBox(color: ColorMath.parse(s.hex)!, size: 36),
                      onTap: () => controller.select(ColorMath.parse(s.hex)!),
                      trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                        IconButton(tooltip: 'Copy ${s.hex}', icon: const Icon(Icons.copy_rounded, size: 20), onPressed: () => DfFeedback.copy(s.hex, what: s.name)),
                        IconButton(tooltip: 'Delete ${s.name}', icon: const Icon(Icons.delete_outline_rounded, size: 20), onPressed: () => controller.deleteSaved(s)),
                      ]),
                    ),
                ]),
                const SizedBox(height: 8),
              ],
          ],
        );
      }),
    );
  }
}

class _AddColor extends StatelessWidget {
  const _AddColor({required this.onAdd});
  final Future<void> Function(Rgb) onAdd;

  @override
  Widget build(BuildContext context) {
    return DfLocal<_AddColorController>(
      create: _AddColorController.new,
      builder: (c) => Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Expanded(
          child: TextField(
            controller: c.text,
            autocorrect: false,
            decoration: InputDecoration(labelText: 'Colour value', hintText: '#2563EB', errorText: c.error, errorMaxLines: 2),
            onSubmitted: (_) => c.submit(onAdd),
          ),
        ),
        const SizedBox(width: 8),
        Padding(padding: const EdgeInsets.only(top: 4), child: FilledButton.tonal(onPressed: () => c.submit(onAdd), child: const Text('Add'))),
      ]),
    );
  }
}

/// Local state of [_AddColor]: the typed value and its validation error.
class _AddColorController extends GetxController {
  late final TextEditingController text;
  String? error;

  @override
  void onInit() {
    super.onInit();
    text = TextEditingController();
  }

  Future<void> submit(Future<void> Function(Rgb) onAdd) async {
    final c = ColorMath.parse(text.text);
    if (c == null) {
      error = text.text.trim().isEmpty ? 'Enter a colour' : 'Use #RRGGBB, rgb(r, g, b) or hsl(h, s%, l%)';
      update();
      return;
    }
    error = null;
    update();
    await onAdd(c.opaque);
    if (!isClosed) text.clear();
  }

  @override
  void onClose() {
    text.dispose();
    super.onClose();
  }
}
