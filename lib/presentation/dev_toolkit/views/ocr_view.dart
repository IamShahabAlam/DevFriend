import 'dart:io';
import 'dart:isolate';

import 'package:camera/camera.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:get/get.dart';
import 'package:google_mlkit_text_recognition/google_mlkit_text_recognition.dart';
import 'package:path_provider/path_provider.dart';
import 'package:permission_handler/permission_handler.dart';

import '../../../app/utils/custom_functions/logger.dart';
import '../../../app/config/tokens.dart';
import '../../../app/utils/custom_widgets/df_components.dart';
import '../../../app/utils/custom_widgets/df_io.dart';
import '../../../app/utils/custom_widgets/df_local.dart';
import '../../../app/utils/custom_widgets/df_page.dart';
import '../../../domain/dev_toolkit/image_tools.dart';
import 'kit_widgets.dart';

/// KIT-18 OCR with ML Kit text recognition v2, fully on device. The Latin-script model is bundled in
/// the app (Android: `com.google.mlkit:text-recognition`, not the Play-services download variant;
/// iOS: the GoogleMLKit/TextRecognition pod), so nothing is downloaded or uploaded. Other scripts
/// (Chinese, Devanagari, Japanese, Korean) are not bundled in this build and are not offered.
/// The image and text are transient.
class OcrController extends GetxController {
  final text = TextEditingController();
  final imagePath = RxnString();
  final busy = false.obs;
  final error = RxnString();
  final errorAction = RxnString();
  final ran = false.obs;
  final blocks = 0.obs;
  final isSample = false.obs; // the generated sample is loaded: show its known text for comparison
  bool _capturedTemp = false;

  static bool get platformSupported => Platform.isAndroid || Platform.isIOS;

  Future<void> pickImage() async {
    try {
      final r = await FilePicker.platform.pickFiles(type: FileType.image);
      final p = r?.files.single.path;
      if (p == null) return;
      await _deleteTemp();
      _setImage(p, temp: false);
    } catch (e) {
      Logger.logs('OcrController.pickImage: $e');
      DfFeedback.toast('The image picker could not be opened.', error: true);
    }
  }

  /// Writes the fictional sample (known text, generated on the device) to a temporary file. It is
  /// only recognized when the user taps Extract text.
  Future<void> loadExample() async {
    try {
      final bytes = await Isolate.run(SampleImages.ocrSample);
      final dir = await getTemporaryDirectory();
      final f = File('${dir.path}/devfriend-ocr-sample-${DateTime.now().millisecondsSinceEpoch}.png');
      await f.writeAsBytes(bytes, flush: true);
      await _deleteTemp();
      _setImage(f.path, temp: true);
      isSample.value = true;
    } catch (e) {
      Logger.logs('OcrController.loadExample: $e');
      DfFeedback.toast('The sample image could not be created.', error: true);
    }
  }

  void onCaptured(String path) {
    _deleteTemp();
    _setImage(path, temp: true);
  }

  void _setImage(String p, {required bool temp}) {
    imagePath.value = p;
    _capturedTemp = temp;
    isSample.value = false;
    ran.value = false;
    error.value = null;
    errorAction.value = null;
    text.clear();
  }

  Future<void> recognize() async {
    final p = imagePath.value;
    error.value = null;
    errorAction.value = null;
    if (p == null) {
      error.value = 'Choose or take a photo first.';
      return;
    }
    if (!platformSupported) {
      error.value = 'On-device text recognition is available on Android and iOS only.';
      return;
    }
    busy.value = true;
    final recognizer = TextRecognizer(script: TextRecognitionScript.latin);
    try {
      final r = await recognizer.processImage(InputImage.fromFilePath(p));
      text.text = r.text; // exactly what the model returned, possibly empty
      blocks.value = r.blocks.length;
      ran.value = true;
    } on MissingPluginException {
      error.value = 'Text recognition is not available in this build.';
    } on PlatformException catch (e) {
      Logger.logs('OcrController.recognize: ${e.code} ${e.message}');
      error.value = 'Text recognition failed (${e.message ?? e.code}). The image may be unsupported or damaged.';
    } catch (e) {
      Logger.logs('OcrController.recognize: $e');
      error.value = 'Text recognition failed.';
    } finally {
      await recognizer.close();
      busy.value = false;
    }
  }

  Future<void> _deleteTemp() async {
    final p = imagePath.value;
    if (_capturedTemp && p != null) {
      try {
        await File(p).delete();
      } catch (_) {}
    }
    _capturedTemp = false;
  }

  void reset() {
    _deleteTemp();
    imagePath.value = null;
    isSample.value = false;
    text.clear();
    ran.value = false;
    error.value = null;
  }

  @override
  void onClose() {
    _deleteTemp();
    text.dispose();
    super.onClose();
  }
}

class OcrBinding implements Bindings {
  @override
  void dependencies() => Get.lazyPut(OcrController.new);
}

class OcrView extends GetView<OcrController> {
  const OcrView({super.key});

  Future<void> _capture(BuildContext context) async {
    final path = await showDialog<String>(context: context, builder: (_) => const Dialog.fullscreen(child: _CaptureView()));
    if (path != null) controller.onCaptured(path);
  }

  @override
  Widget build(BuildContext context) {
    final c = controller;
    return DfPage(
      title: 'OCR text extractor',
      toolId: 'kit.ocr',
      bottom: DfPrimaryBar(children: [
        OutlinedButton(onPressed: c.reset, child: const Text('Reset')),
        Obx(() => FilledButton(onPressed: c.busy.value || c.imagePath.value == null ? null : c.recognize, child: Text(c.busy.value ? 'Reading…' : 'Extract text'))),
      ]),
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const KitIntro(icon: Icons.document_scanner_rounded, text: 'Recognize printed text in a photo, on this device. Nothing is uploaded.'),
          if (!OcrController.platformSupported)
            const Padding(padding: EdgeInsets.only(bottom: 12), child: DfBanner('On-device text recognition needs Android or iOS.', tone: DfTone.neutral, title: 'Not supported')),
          DfCard(
            child: Obx(() {
              final p = c.imagePath.value;
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (p == null)
                    const DfEmptyState(icon: Icons.add_photo_alternate_outlined, title: 'No image selected', message: 'Choose a photo or take one. Sharp, well-lit, straight-on text works best.')
                  else
                    ClipRRect(
                      borderRadius: BorderRadius.circular(DfTokens.rMedium),
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(maxHeight: 240),
                        child: Image.file(File(p), fit: BoxFit.contain, cacheWidth: 900, semanticLabel: 'Image for text recognition', errorBuilder: (_, _, _) => const Text('Preview not available.')),
                      ),
                    ),
                  const SizedBox(height: 8),
                  Wrap(spacing: 8, runSpacing: 8, children: [
                    FilledButton.tonalIcon(onPressed: c.pickImage, icon: const Icon(Icons.image_rounded), label: const Text('Choose image')),
                    OutlinedButton.icon(onPressed: () => _capture(context), icon: const Icon(Icons.photo_camera_rounded), label: const Text('Take photo')),
                  ]),
                  KitExampleButton(onPressed: c.loadExample, label: 'Load sample image'),
                  if (c.isSample.value) Text('Sample image (generated on this device). It contains: ${SampleImages.ocrLines.join(' / ')}', style: context.tt.bodySmall),
                  const SizedBox(height: 12),
                  const KitField(
                    label: 'Language',
                    help: 'Latin-script languages (English, Spanish, French, German, Portuguese, Italian and others). The model ships inside the app, so no download is needed. Arabic, Urdu and other scripts are not supported by this model.',
                    child: Wrap(children: [Chip(label: Text('Latin script'))]),
                  ),
                ],
              );
            }),
          ),
          const SizedBox(height: 16),
          Obx(() {
            if (c.busy.value) return const KitProgress(label: 'Recognizing text on device…');
            if (c.error.value != null) return KitError(c.error.value!);
            if (!c.ran.value) return const KitResultPlaceholder(message: 'Choose an image and tap Extract text.');
            final empty = c.text.text.trim().isEmpty;
            return KitResultCard(
              title: empty ? 'No text found' : 'Extracted text',
              status: empty ? 'Nothing recognized' : '${c.blocks.value} ${c.blocks.value == 1 ? 'block' : 'blocks'} · editable',
              statusTone: empty ? DfTone.warning : DfTone.success,
              onCopy: () => DfFeedback.copy(c.text.text, what: 'Text'),
              onShare: () => DfFeedback.shareText(c.text.text),
              onReset: c.reset,
              children: [
                if (empty) const Padding(padding: EdgeInsets.only(bottom: 8), child: Text('The model did not recognize any text. Try a sharper, closer or better-lit photo.')),
                TextField(controller: c.text, minLines: 4, maxLines: 16, decoration: const InputDecoration(hintText: 'Recognized text appears here; you can edit it.')),
                const SizedBox(height: 8),
                Text('Recognition can make mistakes. Check the text before using it.', style: context.tt.bodySmall),
              ],
            );
          }),
        ],
      ),
    );
  }
}

/// Minimal photo capture with the `camera` plugin. Permission denial shows an honest state with
/// Open settings; the photo is a temporary file deleted on reset/close.
class _CaptureView extends StatelessWidget {
  const _CaptureView();

  Future<void> _take(BuildContext context, _CaptureViewController c) async {
    final path = await c.take();
    if (path != null && context.mounted) Navigator.of(context).pop(path);
  }

  @override
  Widget build(BuildContext context) {
    return DfLocal<_CaptureViewController>(
      create: _CaptureViewController.new,
      builder: (c) => Scaffold(
        appBar: AppBar(
          title: const Text('Take photo'),
          leading: IconButton(tooltip: 'Close', icon: const Icon(Icons.close_rounded), onPressed: () => Navigator.of(context).pop()),
        ),
        body: SafeArea(
          child: c.error != null
              ? Center(
                  child: SingleChildScrollView(
                    child: DfEmptyState(
                      icon: Icons.no_photography_outlined,
                      title: c.denied ? 'Camera permission denied' : 'Camera unavailable',
                      message: c.error!,
                      action: c.denied ? 'Open settings' : null,
                      onAction: c.denied ? () => openAppSettings() : null,
                    ),
                  ),
                )
              : c.cam == null
                  ? const Center(child: CircularProgressIndicator(semanticsLabel: 'Starting camera'))
                  : Column(
                      children: [
                        Expanded(child: Center(child: CameraPreview(c.cam!))),
                        Padding(
                          padding: const EdgeInsets.all(16),
                          child: FilledButton.icon(
                            onPressed: c.taking ? null : () => _take(context, c),
                            icon: const Icon(Icons.camera_rounded),
                            label: Text(c.taking ? 'Capturing…' : 'Capture'),
                            style: FilledButton.styleFrom(minimumSize: const Size(160, DfTokens.minTouch)),
                          ),
                        ),
                      ],
                    ),
        ),
      ),
    );
  }
}

/// Local state of [_CaptureView]: the camera controller and its start/capture status.
class _CaptureViewController extends GetxController {
  CameraController? cam;
  String? error;
  bool denied = false;
  bool taking = false;

  @override
  void onInit() {
    super.onInit();
    _init();
  }

  Future<void> _init() async {
    try {
      final cams = await availableCameras();
      if (isClosed) return;
      if (cams.isEmpty) {
        error = 'No camera is available on this device.';
        update();
        return;
      }
      final back = cams.firstWhere((c) => c.lensDirection == CameraLensDirection.back, orElse: () => cams.first);
      final ctrl = CameraController(back, ResolutionPreset.high, enableAudio: false);
      await ctrl.initialize();
      if (isClosed) {
        await ctrl.dispose();
        return;
      }
      cam = ctrl;
      update();
    } on CameraException catch (e) {
      Logger.logs('OCR capture: ${e.code} ${e.description}');
      if (isClosed) return;
      final isDenied = e.code.contains('Denied') || e.code.contains('Restricted') || e.code.toLowerCase().contains('permission');
      denied = isDenied;
      error = isDenied ? 'Camera permission is denied. You can allow it in Settings, or choose an existing image instead.' : 'The camera could not be started (${e.description ?? e.code}).';
      update();
    } catch (e) {
      Logger.logs('OCR capture: $e');
      if (!isClosed) {
        error = 'The camera is not available here.';
        update();
      }
    }
  }

  /// Takes a photo and returns its temporary path, or null when nothing was taken.
  Future<String?> take() async {
    final c = cam;
    if (c == null || taking) return null;
    taking = true;
    update();
    try {
      final f = await c.takePicture();
      if (isClosed) return null;
      return f.path;
    } catch (e) {
      Logger.logs('OCR take: $e');
      if (!isClosed) {
        taking = false;
        update();
      }
      DfFeedback.toast('The photo could not be taken.', error: true);
      return null;
    }
  }

  @override
  void onClose() {
    cam?.dispose();
    super.onClose();
  }
}
