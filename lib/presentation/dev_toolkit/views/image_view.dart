import 'dart:isolate';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../../app/utils/custom_functions/logger.dart';
import '../../../app/config/tokens.dart';
import '../../../app/utils/custom_functions/format.dart';
import '../../../app/utils/custom_widgets/df_components.dart';
import '../../../app/utils/custom_widgets/df_io.dart';
import '../../../app/utils/custom_widgets/df_page.dart';
import '../../../data/repositories/dev_toolkit/kit_prefs.dart';
import '../../../domain/dev_toolkit/image_tools.dart';
import 'kit_widgets.dart';

/// KIT-17 image utilities: resize (aspect ratio kept by default), JPEG quality / PNG compression,
/// format conversion and an output preview with real dimensions and size. Work runs in a background
/// isolate; the original file is only read, and the result is exported as a new copy.
class ImageToolController extends GetxController {
  static const tool = 'image';
  static const maxBytes = 30 * 1000 * 1000;

  final width = TextEditingController();
  final height = TextEditingController();
  final keepAspect = true.obs;
  final format = ImageOutFormat.jpeg.obs;
  final quality = 85.0.obs;
  final pngLevel = 6.0.obs;
  final source = Rxn<Uint8List>();
  final sourceName = ''.obs;
  final info = Rxn<ImageInfoResult>();
  final busy = false.obs;
  final output = Rxn<ImageJobResult>();
  final error = RxnString();

  @override
  void onInit() {
    super.onInit();
    _load();
  }

  Future<void> _load() async {
    keepAspect.value = await KitPrefs.get<bool>(tool, 'keepAspect', true);
    final f = await KitPrefs.get<String>(tool, 'format', ImageOutFormat.jpeg.name);
    format.value = ImageOutFormat.values.firstWhere((e) => e.name == f, orElse: () => ImageOutFormat.jpeg);
    quality.value = await KitPrefs.get<double>(tool, 'quality', 85);
    pngLevel.value = await KitPrefs.get<double>(tool, 'pngLevel', 6);
    final w = await KitPrefs.get<int?>(tool, 'width', null);
    if (w != null) width.text = '$w';
  }

  void setKeepAspect(bool v) {
    keepAspect.value = v;
    KitPrefs.set(tool, 'keepAspect', v);
    if (v) _syncHeight();
  }

  void setFormat(ImageOutFormat f) {
    format.value = f;
    KitPrefs.set(tool, 'format', f.name);
  }

  void setQuality(double v) {
    quality.value = v;
    KitPrefs.set(tool, 'quality', v);
  }

  void setPngLevel(double v) {
    pngLevel.value = v;
    KitPrefs.set(tool, 'pngLevel', v);
  }

  /// With "keep aspect ratio", the height follows the width.
  void onWidthChanged(String _) {
    if (keepAspect.value) _syncHeight();
  }

  void _syncHeight() {
    final i = info.value;
    final w = int.tryParse(width.text.trim());
    if (i == null || w == null || w < 1) return;
    height.text = '${ImageTools.fitSize(i.width, i.height, w, null).$2}';
  }

  Future<void> pick() async {
    error.value = null;
    try {
      final f = await KitFiles.pick(type: FileType.image);
      if (f == null) return;
      final bytes = await KitFiles.readLimited(f, maxBytes: maxBytes, what: 'image');
      if (bytes == null) return;
      final i = ImageTools.probe(bytes);
      source.value = bytes;
      sourceName.value = f.name;
      info.value = i;
      output.value = null;
      if (width.text.trim().isEmpty || int.tryParse(width.text.trim()) == null) width.text = '${i.width}';
      _syncHeight();
      if (!keepAspect.value && height.text.trim().isEmpty) height.text = '${i.height}';
    } on ImageError catch (e) {
      error.value = e.message;
    } catch (e) {
      Logger.logs('ImageToolController.pick: $e');
      error.value = 'The image could not be opened.';
    }
  }

  /// Fictional sample photo generated on the device (never auto-processed).
  Future<void> loadExample() async {
    error.value = null;
    busy.value = true;
    try {
      final bytes = await Isolate.run(SampleImages.photoSample);
      final i = ImageTools.probe(bytes);
      source.value = bytes;
      sourceName.value = 'devfriend-sample.jpg';
      info.value = i;
      output.value = null;
      width.text = '${(i.width / 2).round()}';
      _syncHeight();
      if (!keepAspect.value) height.text = '${(i.height / 2).round()}';
    } catch (e) {
      Logger.logs('ImageToolController.loadExample: $e');
      error.value = 'The sample image could not be created.';
    } finally {
      busy.value = false;
    }
  }

  void halfSize() {
    final i = info.value;
    if (i == null) return;
    width.text = '${(i.width / 2).round().clamp(1, ImageTools.maxDimension)}';
    _syncHeight();
    if (!keepAspect.value) height.text = '${(i.height / 2).round().clamp(1, ImageTools.maxDimension)}';
  }

  Future<void> run() async {
    error.value = null;
    output.value = null;
    final src = source.value;
    if (src == null) {
      error.value = 'Choose an image first.';
      return;
    }
    final w = width.text.trim().isEmpty ? null : int.tryParse(width.text.trim());
    final h = keepAspect.value || height.text.trim().isEmpty ? null : int.tryParse(height.text.trim());
    if ((width.text.trim().isNotEmpty && w == null) || (!keepAspect.value && height.text.trim().isNotEmpty && h == null)) {
      error.value = 'Width and height must be whole numbers.';
      return;
    }
    if (w != null) KitPrefs.set(tool, 'width', w);
    busy.value = true;
    try {
      output.value = await ImageTools.processInBackground(src, width: w, height: h, keepAspect: keepAspect.value, format: format.value, quality: quality.value.round(), pngLevel: pngLevel.value.round());
    } on ImageError catch (e) {
      error.value = e.message;
    } catch (e) {
      Logger.logs('ImageToolController.run: $e');
      error.value = 'The image could not be processed (it may be too large for this device).';
    } finally {
      busy.value = false;
    }
  }

  String get outName {
    final base = sourceName.value.contains('.') ? sourceName.value.substring(0, sourceName.value.lastIndexOf('.')) : (sourceName.value.isEmpty ? 'image' : sourceName.value);
    final o = output.value!;
    return '$base-${o.width}x${o.height}.${o.format.ext}';
  }

  void reset() {
    source.value = null;
    info.value = null;
    output.value = null;
    error.value = null;
    sourceName.value = '';
    width.clear();
    height.clear();
  }

  @override
  void onClose() {
    width.dispose();
    height.dispose();
    super.onClose();
  }
}

class ImageToolBinding implements Bindings {
  @override
  void dependencies() => Get.lazyPut(ImageToolController.new);
}

class ImageToolView extends GetView<ImageToolController> {
  const ImageToolView({super.key});

  @override
  Widget build(BuildContext context) {
    final c = controller;
    return DfPage(
      title: 'Image utilities',
      toolId: 'kit.image',
      bottom: DfPrimaryBar(children: [
        OutlinedButton(onPressed: c.reset, child: const Text('Reset')),
        Obx(() => FilledButton(onPressed: c.busy.value || c.source.value == null ? null : c.run, child: Text(c.busy.value ? 'Processing…' : 'Process image'))),
      ]),
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const KitIntro(icon: Icons.image_rounded, text: 'Resize, compress and convert an image. The original is never changed: you export a new copy.'),
          DfCard(
            child: Obx(() {
              final i = c.info.value;
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (c.source.value == null) ...[
                    DfEmptyState(icon: Icons.add_photo_alternate_outlined, title: 'No image selected', message: 'JPEG, PNG, GIF, WebP, BMP or TIFF, up to 30 MB.', action: 'Choose image', onAction: c.pick),
                    KitExampleButton(onPressed: c.busy.value ? () {} : c.loadExample, label: 'Load sample image'),
                  ] else ...[
                    ClipRRect(
                      borderRadius: BorderRadius.circular(DfTokens.rMedium),
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(maxHeight: 220),
                        child: Image.memory(c.source.value!, fit: BoxFit.contain, cacheWidth: 800, semanticLabel: 'Selected image', errorBuilder: (_, _, _) => const Text('Preview not available for this format.')),
                      ),
                    ),
                    const SizedBox(height: 8),
                    Text('${c.sourceName.value} · ${i!.format} · ${i.width}×${i.height} px · ${Format.bytes(i.bytes)}', style: context.tt.bodySmall),
                    Align(alignment: Alignment.centerLeft, child: TextButton.icon(onPressed: c.pick, icon: const Icon(Icons.swap_horiz_rounded, size: 18), label: const Text('Choose another image'))),
                  ],
                  const Divider(),
                  KitSwitch(title: 'Keep aspect ratio', value: c.keepAspect.value, onChanged: c.setKeepAspect),
                  Wrap(spacing: 12, runSpacing: 8, children: [
                    SizedBox(width: 140, child: TextField(controller: c.width, keyboardType: TextInputType.number, onChanged: c.onWidthChanged, decoration: const InputDecoration(labelText: 'Width (px)'))),
                    SizedBox(width: 140, child: TextField(controller: c.height, enabled: !c.keepAspect.value, keyboardType: TextInputType.number, decoration: InputDecoration(labelText: c.keepAspect.value ? 'Height (auto)' : 'Height (px)'))),
                    if (i != null) TextButton(onPressed: c.halfSize, child: const Text('50%')),
                  ]),
                  const SizedBox(height: 12),
                  KitField(
                    label: 'Output format',
                    help: 'WebP files can be opened, but WebP output is not available: the image library used on-device has no WebP encoder.',
                    child: KitChoice<ImageOutFormat>(values: ImageOutFormat.values, selected: c.format.value, label: (f) => f.label, onSelected: c.setFormat),
                  ),
                  if (c.format.value == ImageOutFormat.jpeg)
                    DfSliderField(label: 'JPEG quality', value: c.quality.value, min: 10, max: 100, divisions: 18, unit: '%', onChanged: c.setQuality)
                  else if (c.format.value == ImageOutFormat.png)
                    DfSliderField(label: 'PNG compression (lossless)', value: c.pngLevel.value, min: 0, max: 9, divisions: 9, onChanged: c.setPngLevel),
                ],
              );
            }),
          ),
          const SizedBox(height: 16),
          Obx(() {
            if (c.busy.value) return const KitProgress(label: 'Processing in the background…');
            if (c.error.value != null) return KitError(c.error.value!);
            final o = c.output.value;
            if (o == null) return const KitResultPlaceholder(message: 'Choose an image, set the options and tap Process image.');
            final src = c.info.value!;
            final pct = src.bytes == 0 ? 0 : (o.bytes.length * 100 / src.bytes).round();
            return KitResultCard(
              title: 'Output ${o.format.label}',
              status: '${o.width}×${o.height} · ${Format.bytes(o.bytes.length)}',
              statusTone: DfTone.info,
              onSave: () => KitFiles.saveCopy(o.bytes, c.outName, mime: o.format.mime),
              onShare: () => DfFeedback.shareBytes(o.bytes, c.outName, mime: o.format.mime),
              onReset: c.reset,
              children: [
                ClipRRect(
                  borderRadius: BorderRadius.circular(DfTokens.rMedium),
                  child: ConstrainedBox(constraints: const BoxConstraints(maxHeight: 220), child: Image.memory(o.bytes, fit: BoxFit.contain, cacheWidth: 800, semanticLabel: 'Processed image')),
                ),
                const SizedBox(height: 8),
                Text('${Format.bytes(o.bytes.length)} ($pct% of the original ${Format.bytes(src.bytes)})'),
                for (final n in o.notes) Padding(padding: const EdgeInsets.only(top: 4), child: Text('• $n', style: context.tt.bodySmall)),
              ],
            );
          }),
        ],
      ),
    );
  }
}
