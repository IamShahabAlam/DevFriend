import 'dart:convert';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:barcode_widget/barcode_widget.dart';
import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:mobile_scanner/mobile_scanner.dart' show BarcodeFormat;

import '../../../app/utils/custom_functions/logger.dart';
import '../../../app/config/tokens.dart';
import '../../../app/utils/custom_widgets/df_components.dart';
import '../../../app/utils/custom_widgets/df_io.dart';
import '../../../app/utils/custom_widgets/df_page.dart';
import '../../../data/repositories/dev_toolkit/kit_prefs.dart';
import '../../../domain/dev_toolkit/barcode_tools.dart';
import 'kit_widgets.dart';
import 'scanner_widgets.dart';

/// KIT-02 QR generator & scanner. Generate for text/URL and export a PNG; scan with the camera or
/// from an imported image. Decoded links are previewed and opened only on an explicit tap.
class QrController extends GetxController {
  static const tool = 'qr';
  static const maxBytes = 2000; // comfortably below QR v40 capacity at every correction level

  final text = TextEditingController();
  final scanMode = false.obs;
  final level = BarcodeQRCorrectionLevel.medium.obs;
  final generated = RxnString();
  final error = RxnString();
  final cameraOn = false.obs;
  final scanning = false.obs;
  final scanned = Rxn<ScannedCode>();
  final scanError = RxnString();
  final exporting = false.obs;

  @override
  void onInit() {
    super.onInit();
    KitPrefs.get<String>(tool, 'level', BarcodeQRCorrectionLevel.medium.name)
        .then((l) => level.value = BarcodeQRCorrectionLevel.values.firstWhere((e) => e.name == l, orElse: () => BarcodeQRCorrectionLevel.medium));
  }

  void setLevel(BarcodeQRCorrectionLevel l) {
    level.value = l;
    KitPrefs.set(tool, 'level', l.name);
    if (generated.value != null) generate();
  }

  void setScanMode(bool v) {
    scanMode.value = v;
    cameraOn.value = false;
  }

  void loadExample() {
    text.text = 'https://example.test/devfriend?utm=demo';
    generated.value = null;
    error.value = null;
  }

  void generate() {
    error.value = null;
    generated.value = null;
    final t = text.text;
    if (t.isEmpty) {
      error.value = 'Enter text or a URL to encode.';
      return;
    }
    final len = utf8.encode(t).length;
    if (len > maxBytes) {
      error.value = 'This is $len bytes; keep QR content under $maxBytes bytes so phones can scan it reliably.';
      return;
    }
    if (!Barcode.qrCode(errorCorrectLevel: level.value).isValid(t)) {
      error.value = 'This content cannot be encoded at the selected error-correction level. Choose a lower level or shorten it.';
      return;
    }
    generated.value = t;
  }

  Future<Uint8List?> _png() async {
    final data = generated.value;
    if (data == null) return null;
    exporting.value = true;
    try {
      final lvl = level.value;
      return await Isolate.run(() => CodeRenderer.qrPng(data, level: lvl));
    } catch (e) {
      Logger.logs('QrController._png: $e');
      DfFeedback.toast('The PNG could not be created.', error: true);
      return null;
    } finally {
      exporting.value = false;
    }
  }

  Future<void> savePng() async {
    final b = await _png();
    if (b != null) await KitFiles.saveCopy(b, 'devfriend-qr.png', mime: 'image/png');
  }

  Future<void> sharePng() async {
    final b = await _png();
    if (b != null) await DfFeedback.shareBytes(b, 'devfriend-qr.png', mime: 'image/png');
  }

  Future<void> scanImage() async {
    scanError.value = null;
    scanned.value = null;
    cameraOn.value = false;
    scanning.value = true;
    try {
      final r = await ScanTools.fromImage(const [BarcodeFormat.qrCode]);
      if (r != null) scanned.value = r;
    } on String catch (m) {
      scanError.value = m;
    } catch (e) {
      Logger.logs('QrController.scanImage: $e');
      scanError.value = 'The image could not be scanned.';
    } finally {
      scanning.value = false;
    }
  }

  void startCamera() {
    scanned.value = null;
    scanError.value = null;
    cameraOn.value = true;
  }

  void onDetected(ScannedCode c) {
    scanned.value = c;
    cameraOn.value = false;
  }

  void reset() {
    text.clear();
    generated.value = null;
    error.value = null;
    scanned.value = null;
    scanError.value = null;
    cameraOn.value = false;
  }

  @override
  void onClose() {
    text.dispose();
    super.onClose();
  }
}

class QrBinding implements Bindings {
  @override
  void dependencies() => Get.lazyPut(QrController.new);
}

String _levelLabel(BarcodeQRCorrectionLevel l) => switch (l) {
      BarcodeQRCorrectionLevel.low => 'L · 7%',
      BarcodeQRCorrectionLevel.medium => 'M · 15%',
      BarcodeQRCorrectionLevel.quartile => 'Q · 25%',
      BarcodeQRCorrectionLevel.high => 'H · 30%',
    };

class QrView extends GetView<QrController> {
  const QrView({super.key});

  @override
  Widget build(BuildContext context) {
    final c = controller;
    return DfPage(
      title: 'QR generator & scanner',
      toolId: 'kit.qr',
      bottom: DfPrimaryBar(children: [
        OutlinedButton(onPressed: c.reset, child: const Text('Reset')),
        Obx(() => c.scanMode.value
            ? FilledButton(onPressed: c.scanning.value ? null : c.scanImage, child: const Text('Scan an image'))
            : FilledButton(onPressed: c.generate, child: const Text('Generate QR'))),
      ]),
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const KitIntro(icon: Icons.qr_code_2_rounded, text: 'Generate a QR code for text or a link, or scan one. Scanned links are never opened automatically.'),
          Obx(() => KitChoice<bool>(values: const [false, true], selected: c.scanMode.value, label: (v) => v ? 'Scan' : 'Generate', onSelected: c.setScanMode)),
          const SizedBox(height: 12),
          Obx(() => c.scanMode.value ? _scan(context) : _generate(context)),
        ],
      ),
    );
  }

  Widget _generate(BuildContext context) {
    final c = controller;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        DfCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              DfTextArea(controller: c.text, label: 'Text or URL', minLines: 2, maxLines: 6, mono: false),
              KitExampleButton(onPressed: c.loadExample),
              KitField(
                label: 'Error correction',
                help: 'Higher levels survive damage better but make the code denser.',
                child: KitChoice<BarcodeQRCorrectionLevel>(values: BarcodeQRCorrectionLevel.values, selected: c.level.value, label: _levelLabel, onSelected: c.setLevel),
              ),
            ],
          ),
        ),
        const SizedBox(height: 16),
        if (c.error.value != null)
          KitError(c.error.value!)
        else if (c.generated.value == null)
          const KitResultPlaceholder(message: 'Enter text and tap Generate QR.')
        else
          KitResultCard(
            title: 'QR code',
            status: '${utf8.encode(c.generated.value!).length} bytes · ${_levelLabel(c.level.value).split(' ').first}',
            onCopy: () => DfFeedback.copy(c.generated.value!, what: 'Text'),
            onShare: c.exporting.value ? null : c.sharePng,
            onSave: c.exporting.value ? null : c.savePng,
            onReset: c.reset,
            children: [
              Center(
                child: Container(
                  padding: const EdgeInsets.all(16),
                  decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(DfTokens.rMedium)), // codes are always black on white
                  child: Semantics(
                    label: 'QR code for ${c.generated.value}',
                    image: true,
                    child: BarcodeWidget(
                      barcode: Barcode.qrCode(errorCorrectLevel: c.level.value),
                      data: c.generated.value!,
                      width: 220,
                      height: 220,
                      color: Colors.black,
                      backgroundColor: Colors.white,
                      drawText: false,
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 8),
              Text('Save and Share export a ${CodeRendererInfo.qrSize} px PNG.', style: context.tt.bodySmall, textAlign: TextAlign.center),
            ],
          ),
      ],
    );
  }

  Widget _scan(BuildContext context) {
    final c = controller;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        DfCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (c.cameraOn.value)
                KitCameraScanner(formats: const [BarcodeFormat.qrCode], onDetected: c.onDetected, onClose: () => c.cameraOn.value = false)
              else
                Wrap(spacing: 8, runSpacing: 8, children: [
                  FilledButton.tonalIcon(onPressed: c.startCamera, icon: const Icon(Icons.photo_camera_rounded), label: const Text('Scan with camera')),
                  OutlinedButton.icon(onPressed: c.scanning.value ? null : c.scanImage, icon: const Icon(Icons.image_rounded), label: const Text('Scan an image')),
                ]),
              const SizedBox(height: 8),
              Text('The camera is used only while the scanner is open. Images are read once and not kept.', style: context.tt.bodySmall),
            ],
          ),
        ),
        const SizedBox(height: 16),
        if (c.scanning.value)
          const KitProgress(label: 'Reading the image…')
        else if (c.scanError.value != null)
          KitError(c.scanError.value!)
        else if (c.scanned.value != null)
          ScannedResultCard(code: c.scanned.value!, onReset: c.reset)
        else
          const KitResultPlaceholder(message: 'Scan with the camera or pick an image that contains a QR code.'),
      ],
    );
  }
}

class CodeRendererInfo {
  CodeRendererInfo._();
  static const qrSize = 768;
}
